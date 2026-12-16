import Combine
import Foundation
import SwiftUI

@MainActor
public final class DeviceMonitor: ObservableObject {
    @Published public private(set) var devices: [ZTEDeviceSnapshot] = []
    @Published public private(set) var lastKnownSnapshot: ZTEDeviceSnapshot?
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var lastScanError: String?
    @Published public private(set) var lastUpdatedAt: Date?
    @Published public var isPopoverOpen: Bool = false {
        didSet {
            if isPopoverOpen != oldValue {
                reschedulePolling()
                if isPopoverOpen {
                    Task { await refreshNow() }
                }
            }
        }
    }

    public let settings: AppSettings
    public let apiClient: ZTEAPIClient
    public let keychain: KeychainStore

    private let discovery = NetworkDiscovery()
    private var pollingTask: Task<Void, Never>?
    private var refreshInFlight = false
    private var cancellables: Set<AnyCancellable> = []

    public init(
        settings: AppSettings,
        apiClient: ZTEAPIClient = ZTEAPIClient(),
        keychain: KeychainStore = .shared
    ) {
        self.settings = settings
        self.apiClient = apiClient
        self.keychain = keychain
        observeSettings()
    }

    public var activeDevice: ZTEDeviceSnapshot? {
        if let match = devices.first(where: { $0.id == settings.selectedDeviceID }) {
            return match
        }
        return devices.first
    }

    public var isConnected: Bool {
        !devices.isEmpty
    }

    /// Controls `MenuBarExtra(isInserted:)` when the user enables auto-hide while offline.
    public var shouldShowMenuBarExtra: Bool {
        if !settings.autoHideWhenOffline {
            return true
        }
        return isConnected
    }

    public func start() {
        NotificationManager.shared.requestPermissionIfNeeded()

        discovery.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refreshNow()
            }
        }

        Task {
            await refreshNow()
        }
    }

    public func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        discovery.stopMonitoring()
    }

    public func selectDevice(_ id: String) {
        settings.selectedDeviceID = id
        objectWillChange.send()
    }

    public func refreshNow() async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        isScanning = true
        defer {
            refreshInFlight = false
            isScanning = false
        }

        let gateways = discovery.discoverCandidateGateways(customHosts: settings.customGateways)
        let keychainRef = self.keychain
        let clientRef = self.apiClient

        var found: [ZTEDeviceSnapshot] = []
        await withTaskGroup(of: ZTEDeviceSnapshot?.self) { group in
            for gw in gateways {
                group.addTask {
                    await clientRef.probeAndFetch(gateway: gw) { deviceID, host in
                        keychainRef.password(for: deviceID) ?? keychainRef.password(for: host)
                    }
                }
            }
            for await maybeSnapshot in group {
                if let snap = maybeSnapshot {
                    found.append(snap)
                }
            }
        }

        // Deduplicate by device ID (in case both default route and custom gateway point to same host)
        var uniqueByID: [String: ZTEDeviceSnapshot] = [:]
        for snap in found {
            if let existing = uniqueByID[snap.id] {
                if snap.connectionMedium == .usb && existing.connectionMedium != .usb {
                    uniqueByID[snap.id] = snap
                }
            } else {
                uniqueByID[snap.id] = snap
            }
        }

        let sorted = uniqueByID.values.sorted { lhs, rhs in
            if lhs.host == "192.168.0.1" && rhs.host != "192.168.0.1" { return true }
            if rhs.host == "192.168.0.1" && lhs.host != "192.168.0.1" { return false }
            return lhs.displayTitle < rhs.displayTitle
        }

        devices = sorted
        lastUpdatedAt = Date()

        if let current = activeDevice {
            lastKnownSnapshot = current
            lastScanError = nil
            if settings.selectedDeviceID != current.id {
                settings.selectedDeviceID = current.id
            }
            for snap in sorted {
                NotificationManager.shared.evaluate(snapshot: snap, settings: settings)
            }
        } else {
            lastScanError = gateways.isEmpty ? "未检测到活跃局域网网关" : nil
        }

        reschedulePolling()
    }

    public func saveAndVerifyPassword(_ password: String, for deviceID: String, host: String) async -> AuthState {
        await apiClient.clearLoginFailure(for: deviceID, host: host)
        let result = await apiClient.testLogin(host: host, password: password)
        if result == .authenticated {
            keychain.savePassword(password, for: deviceID)
            await refreshNow()
        }
        return result
    }

    public func deletePassword(for account: String, host: String?) async {
        keychain.deletePassword(for: account)
        if let host {
            await apiClient.clearLoginFailure(for: account, host: host)
            await apiClient.resetSession(for: host)
        }
        await refreshNow()
    }

    // MARK: - SMS Actions

    public func markSMSRead(messageIDs: [String], on device: ZTEDeviceSnapshot) async -> String? {
        let password = keychain.password(for: device.id) ?? keychain.password(for: device.host)
        do {
            try await apiClient.markSMSRead(host: device.host, ids: messageIDs, password: password)
            await refreshNow()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func deleteSMS(messageID: String, on device: ZTEDeviceSnapshot) async -> String? {
        let password = keychain.password(for: device.id) ?? keychain.password(for: device.host)
        do {
            try await apiClient.deleteSMS(host: device.host, ids: [messageID], password: password)
            await refreshNow()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func sendSMS(to number: String, body: String, on device: ZTEDeviceSnapshot) async -> String? {
        let password = keychain.password(for: device.id) ?? keychain.password(for: device.host)
        do {
            try await apiClient.sendSMS(
                host: device.host,
                number: number,
                message: body,
                simSlot: device.simSlot,
                password: password
            )
            await refreshNow()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func observeSettings() {
        settings.objectWillChange
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.reschedulePolling()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    private func reschedulePolling() {
        pollingTask?.cancel()
        pollingTask = nil

        // Power-efficient adaptive polling:
        // - Connected + popover open: fast interval (default 2s)
        // - Connected + popover closed: background interval (default 10s)
        // - Offline + popover closed: paused (woken automatically by NWPathMonitor on network change!)
        // - Offline + popover open: gentle retry every 6s so user sees device appear quickly
        let interval: Double?
        if isConnected {
            interval = isPopoverOpen
                ? max(1.0, settings.activePollingInterval)
                : max(3.0, settings.backgroundPollingInterval)
        } else if isPopoverOpen {
            interval = 6.0
        } else {
            interval = nil
        }

        guard let interval else { return }

        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled else { break }
                await self?.refreshNow()
            }
        }
    }
}
