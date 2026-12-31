import Combine
import Foundation
import SwiftUI

@MainActor
public final class DeviceMonitor: ObservableObject {
    @Published public private(set) var devices: [ZTEDeviceSnapshot] = []
    @Published public private(set) var mihomoByDeviceID: [String: MihomoAvailability] = [:]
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
    public let mihomoClient: MihomoAPIClient
    public let keychain: KeychainStore

    private let discovery = NetworkDiscovery()
    private var pollingTask: Task<Void, Never>?
    private var networkFollowUpTask: Task<Void, Never>?
    private var refreshInFlight = false
    private var pendingRefreshAfterInFlight = false
    private var cancellables: Set<AnyCancellable> = []
    /// In-memory-only passwords used when "保存登录密码" is enabled without "自动登录".
    /// Never written to disk and cleared automatically when the app quits.
    private var sessionPasswords: [String: String] = [:]
    private var lastAutoLoginEnabled: Bool = false

    public init(
        settings: AppSettings,
        apiClient: ZTEAPIClient = ZTEAPIClient(),
        mihomoClient: MihomoAPIClient = MihomoAPIClient(),
        keychain: KeychainStore = .shared
    ) {
        self.settings = settings
        self.apiClient = apiClient
        self.mihomoClient = mihomoClient
        self.keychain = keychain
        self.lastAutoLoginEnabled = settings.shouldPersistAndAutoLoginRouter
        observeSettings()
    }

    public var activeDevice: ZTEDeviceSnapshot? {
        if let match = devices.first(where: { $0.id == settings.selectedDeviceID }) {
            return match
        }
        return devices.first
    }

    public var activeMihomo: MihomoAvailability {
        guard settings.enableProxyControl else { return .disabled }
        guard let device = activeDevice else { return .unavailable }
        return mihomoByDeviceID[device.id] ?? .unavailable
    }

    public var activeMihomoSnapshot: MihomoSnapshot? {
        activeMihomo.snapshot
    }

    public var isConnected: Bool {
        !devices.isEmpty
    }

    /// Controls menu bar visibility when the user enables auto-hide while offline.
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
                guard let self else { return }
                await self.apiClient.clearAllLoginFailures()
                await self.refreshNow()
                self.scheduleNetworkChangeFollowUps()
            }
        }

        Task {
            await refreshNow()
        }
    }

    public func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        networkFollowUpTask?.cancel()
        networkFollowUpTask = nil
        discovery.stopMonitoring()
    }

    /// Wi-Fi / USB DHCP negotiation often finishes 2-6s after the initial NWPathMonitor event.
    /// Schedule brief follow-up probes when offline so `autoHideWhenOffline` always wakes reliably.
    private func scheduleNetworkChangeFollowUps() {
        networkFollowUpTask?.cancel()
        networkFollowUpTask = Task { @MainActor [weak self] in
            for delaySec in [3.0, 4.5] {
                try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                if !self.isConnected {
                    await self.refreshNow()
                }
            }
        }
    }

    public func selectDevice(_ id: String) {
        settings.selectedDeviceID = id
        objectWillChange.send()
    }

    public func refreshNow(forceRetryAuth: Bool = false) async {
        if refreshInFlight {
            pendingRefreshAfterInFlight = true
            return
        }
        refreshInFlight = true
        isScanning = true
        defer {
            refreshInFlight = false
            isScanning = false
            if pendingRefreshAfterInFlight {
                pendingRefreshAfterInFlight = false
                Task { @MainActor [weak self] in
                    await self?.refreshNow()
                }
            }
        }
        if forceRetryAuth {
            await apiClient.clearAllLoginFailures()
        }

        let gateways = discovery.discoverCandidateGateways(customHosts: settings.customGateways)
        let keychainRef = self.keychain
        let clientRef = self.apiClient
        let allowAutoLogin = settings.shouldPersistAndAutoLoginRouter
        let rememberedCarrierSnapshot = settings.allRememberedSlotCarriers()

        var found: [ZTEDeviceSnapshot] = []
        await withTaskGroup(of: ZTEDeviceSnapshot?.self) { group in
            for gw in gateways {
                group.addTask {
                    await clientRef.probeAndFetch(
                        gateway: gw,
                        rememberedCarriersLookup: { deviceID in
                            rememberedCarrierSnapshot[deviceID] ?? [:]
                        },
                        passwordLookup: { deviceID, host in
                            guard allowAutoLogin else { return nil }
                            return keychainRef.password(for: deviceID) ?? keychainRef.password(for: host)
                        }
                    )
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

        // Persist detected carrier per (deviceID, simSlot) so physical SIM1/SIM2 show carrier names even when inactive
        for snap in sorted {
            if let slot = snap.simSlot, !slot.isEmpty, snap.carrier != "未知运营商" {
                settings.rememberCarrier(snap.carrier, forDevice: snap.id, slotID: slot)
            }
        }

        devices = sorted
        lastUpdatedAt = Date()

        // Fetch Mihomo status for all discovered ZTE devices when proxy control is enabled
        if settings.enableProxyControl && !sorted.isEmpty {
            let port = settings.mihomoPort
            let mihomoRef = self.mihomoClient
            var mihomoResults: [String: MihomoAvailability] = [:]
            await withTaskGroup(of: (String, MihomoAvailability).self) { group in
                for dev in sorted {
                    let secret = keychainRef.mihomoSecret(for: dev.id) ?? keychainRef.mihomoSecret(for: dev.host)
                    group.addTask {
                        let state = await mihomoRef.fetchSnapshot(host: dev.host, port: port, secret: secret)
                        return (dev.id, state)
                    }
                }
                for await (devID, state) in group {
                    mihomoResults[devID] = state
                }
            }
            mihomoByDeviceID = mihomoResults
        } else {
            if !mihomoByDeviceID.isEmpty {
                mihomoByDeviceID = [:]
            }
        }

        if let current = activeDevice {
            lastKnownSnapshot = current
            lastScanError = nil
            if settings.selectedDeviceID != current.id {
                settings.selectedDeviceID = current.id
            }
            if let snap = mihomoByDeviceID[current.id]?.snapshot, snap.mode != .direct {
                if settings.lastActiveProxyMode != snap.mode {
                    settings.lastActiveProxyMode = snap.mode
                }
            }
            for snap in sorted {
                NotificationManager.shared.evaluate(snapshot: snap, settings: settings)
            }
        } else {
            lastScanError = gateways.isEmpty ? "未检测到活跃局域网网关" : nil
        }

        reschedulePolling()
    }

    public func refreshActiveMihomo() async {
        guard settings.enableProxyControl, let dev = activeDevice else {
            if !settings.enableProxyControl {
                mihomoByDeviceID = [:]
            }
            return
        }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        let state = await mihomoClient.fetchSnapshot(host: dev.host, port: settings.mihomoPort, secret: secret)
        mihomoByDeviceID[dev.id] = state
        if let snap = state.snapshot, snap.mode != .direct {
            settings.lastActiveProxyMode = snap.mode
        }
    }

    // MARK: - Router Credential Actions

    public func hasSessionPassword(for deviceID: String) -> Bool {
        sessionPasswords[deviceID] != nil
    }

    public func clearSessionPasswords() {
        sessionPasswords.removeAll()
        objectWillChange.send()
    }

    public func saveAndVerifyPassword(_ password: String, for deviceID: String, host: String) async -> AuthState {
        await apiClient.clearLoginFailure(for: deviceID, host: host)
        let result = await apiClient.testLogin(host: host, password: password)
        if result == .authenticated {
            switch settings.routerPasswordPersistenceMode {
            case .permanentAutoLogin:
                keychain.savePassword(password, for: deviceID)
                sessionPasswords.removeValue(forKey: deviceID)
            case .memoryOnly:
                sessionPasswords[deviceID] = password
                keychain.deletePassword(for: deviceID)
            case .sessionOnly:
                sessionPasswords.removeValue(forKey: deviceID)
                keychain.deletePassword(for: deviceID)
            }
            await refreshNow()
        }
        return result
    }

    public func reloginWithSessionPassword(for deviceID: String, host: String) async -> AuthState? {
        guard let pw = sessionPasswords[deviceID], !pw.isEmpty else { return nil }
        return await saveAndVerifyPassword(pw, for: deviceID, host: host)
    }

    public func logoutSession(for deviceID: String, host: String) async {
        await apiClient.clearLoginFailure(for: deviceID, host: host)
        await apiClient.resetSession(for: host)
        await refreshNow()
    }

    public func deletePassword(for account: String, host: String?) async {
        keychain.deletePassword(for: account)
        sessionPasswords.removeValue(forKey: account)
        if let host {
            await apiClient.clearLoginFailure(for: account, host: host)
            await apiClient.resetSession(for: host)
        }
        await refreshNow()
    }

    private func autoLoginPassword(for device: ZTEDeviceSnapshot) -> String? {
        guard settings.shouldPersistAndAutoLoginRouter else { return nil }
        return keychain.password(for: device.id) ?? keychain.password(for: device.host)
    }

    // MARK: - Mihomo Actions

    public func setProxyEnabled(_ enabled: Bool) async -> String? {
        let targetMode: MihomoMode = enabled ? settings.lastActiveProxyMode : .direct
        return await setProxyMode(targetMode)
    }

    public func setProxyMode(_ mode: MihomoMode) async -> String? {
        guard settings.enableProxyControl, let dev = activeDevice else { return "未检测到在线设备" }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        if mode != .direct {
            settings.lastActiveProxyMode = mode
        }
        do {
            try await mihomoClient.setMode(
                host: dev.host,
                port: settings.mihomoPort,
                secret: secret,
                mode: mode,
                closeConnections: settings.autoCloseConnectionsOnSwitch
            )
            await refreshActiveMihomo()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func selectProxy(_ proxyName: String, inGroup groupName: String) async -> String? {
        guard settings.enableProxyControl, let dev = activeDevice else { return "未检测到在线设备" }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        do {
            try await mihomoClient.selectProxy(
                host: dev.host,
                port: settings.mihomoPort,
                secret: secret,
                group: groupName,
                proxy: proxyName,
                closeConnections: settings.autoCloseConnectionsOnSwitch
            )
            await refreshActiveMihomo()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func testGroupDelay(groupName: String) async -> Result<[String: Int], Error> {
        guard settings.enableProxyControl, let dev = activeDevice else {
            return .failure(MihomoClientError.networkError("未检测到在线设备"))
        }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        do {
            let delays = try await mihomoClient.testGroupDelay(
                host: dev.host,
                port: settings.mihomoPort,
                secret: secret,
                group: groupName
            )
            await refreshActiveMihomo()
            return .success(delays)
        } catch {
            return .failure(error)
        }
    }

    public func testSingleProxyDelay(proxyName: String) async -> Int? {
        guard settings.enableProxyControl, let dev = activeDevice else { return nil }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        let delay = try? await mihomoClient.testSingleProxyDelay(
            host: dev.host,
            port: settings.mihomoPort,
            secret: secret,
            proxyName: proxyName
        )
        await refreshActiveMihomo()
        return delay
    }

    public func updateProvider(name: String) async -> String? {
        guard settings.enableProxyControl, let dev = activeDevice else { return "未检测到在线设备" }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        do {
            try await mihomoClient.updateProvider(
                host: dev.host,
                port: settings.mihomoPort,
                secret: secret,
                providerName: name
            )
            await refreshActiveMihomo()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func closeAllProxyConnections() async -> String? {
        guard settings.enableProxyControl, let dev = activeDevice else { return "未检测到在线设备" }
        let secret = keychain.mihomoSecret(for: dev.id) ?? keychain.mihomoSecret(for: dev.host)
        do {
            try await mihomoClient.closeAllConnections(
                host: dev.host,
                port: settings.mihomoPort,
                secret: secret
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func saveAndVerifyMihomoSecret(_ secret: String, for deviceID: String, host: String) async -> String? {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let res = await mihomoClient.testConnection(host: host, port: settings.mihomoPort, secret: trimmed.isEmpty ? nil : trimmed)
        switch res {
        case .success:
            if trimmed.isEmpty {
                keychain.deleteMihomoSecret(for: deviceID)
            } else {
                keychain.saveMihomoSecret(trimmed, for: deviceID)
            }
            await refreshActiveMihomo()
            return nil
        case .failure(let err):
            return err.localizedDescription
        }
    }

    public func deleteMihomoSecret(for account: String) async {
        keychain.deleteMihomoSecret(for: account)
        await refreshActiveMihomo()
    }

    // MARK: - SIM / Network Switch Actions

    public func switchSIMSlot(_ slot: String, on device: ZTEDeviceSnapshot) async -> String? {
        let password = autoLoginPassword(for: device)
        do {
            try await apiClient.setSimSlot(host: device.host, slot: slot, password: password)
            await refreshNow()
            // Modem re-registration usually takes 2~5s after switching SIM; schedule follow-up polls.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await self?.refreshNow()
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                await self?.refreshNow()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func setDualSIMSmartSwitch(_ enabled: Bool, on device: ZTEDeviceSnapshot) async -> String? {
        let password = autoLoginPassword(for: device)
        do {
            try await apiClient.setDualSimSmartSwitch(host: device.host, enabled: enabled, password: password)
            await refreshNow()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - SMS Actions

    public func markSMSRead(messageIDs: [String], on device: ZTEDeviceSnapshot) async -> String? {
        let password = autoLoginPassword(for: device)
        do {
            try await apiClient.markSMSRead(host: device.host, ids: messageIDs, password: password)
            await refreshNow()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func deleteSMS(messageID: String, on device: ZTEDeviceSnapshot) async -> String? {
        let password = autoLoginPassword(for: device)
        do {
            try await apiClient.deleteSMS(host: device.host, ids: [messageID], password: password)
            await refreshNow()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func sendSMS(to number: String, body: String, on device: ZTEDeviceSnapshot) async -> String? {
        let password = autoLoginPassword(for: device)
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
                guard let self else { return }
                if !self.settings.saveRouterPassword && !self.sessionPasswords.isEmpty {
                    self.sessionPasswords.removeAll()
                }
                let autoLoginNow = self.settings.shouldPersistAndAutoLoginRouter
                if autoLoginNow && !self.lastAutoLoginEnabled && self.isConnected {
                    Task { await self.refreshNow(forceRetryAuth: true) }
                }
                self.lastAutoLoginEnabled = autoLoginNow
                if !self.settings.enableProxyControl && !self.mihomoByDeviceID.isEmpty {
                    self.mihomoByDeviceID = [:]
                } else if self.settings.enableProxyControl && self.isConnected && self.mihomoByDeviceID.isEmpty {
                    Task { await self.refreshActiveMihomo() }
                }
                self.reschedulePolling()
                self.objectWillChange.send()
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
