import Foundation
import ServiceManagement
import SwiftUI

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case compact = "compact"
    case compactWithSpeed = "compactWithSpeed"
    case speedOnly = "speedOnly"
    case iconOnly = "iconOnly"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .compact:
            return "紧凑模式（信号 + 制式 + 电量）"
        case .compactWithSpeed:
            return "紧凑 + 无电池设备显示网速"
        case .speedOnly:
            return "网速优先（信号 + 实时下行）"
        case .iconOnly:
            return "极简图标（仅动态信号图标）"
        }
    }
}

public enum RouterPasswordPersistenceMode: Equatable, Sendable {
    /// Do not save password anywhere; rely solely on router's own session timeout.
    case sessionOnly
    /// Remember password in memory only for current app run; never persist to disk or auto-login in background.
    case memoryOnly
    /// Permanently persist in local AES-256-GCM vault and auto-login when router session expires.
    case permanentAutoLogin

    public static func resolve(savePassword: Bool, autoLogin: Bool) -> RouterPasswordPersistenceMode {
        if savePassword && autoLogin {
            return .permanentAutoLogin
        } else if savePassword {
            return .memoryOnly
        } else {
            return .sessionOnly
        }
    }

    public var shouldPersistToDisk: Bool {
        self == .permanentAutoLogin
    }

    public var shouldAutoLogin: Bool {
        self == .permanentAutoLogin
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    @AppStorage("menuBarDisplayStyle") public var menuBarDisplayStyleRaw: String = MenuBarDisplayStyle.compactWithSpeed.rawValue
    @AppStorage("autoHideWhenOffline") public var autoHideWhenOffline: Bool = false
    @AppStorage("activePollingInterval") public var activePollingInterval: Double = 2.0
    @AppStorage("backgroundPollingInterval") public var backgroundPollingInterval: Double = 10.0
    @AppStorage("notifyLowBattery") public var notifyLowBattery: Bool = true
    @AppStorage("lowBatteryThreshold") public var lowBatteryThreshold: Int = 20
    @AppStorage("notifyNewSMS") public var notifyNewSMS: Bool = true
    @AppStorage("customGatewaysCSV") public var customGatewaysCSV: String = "192.168.0.1"
    @AppStorage("selectedDeviceID") public var selectedDeviceID: String = ""

    // MARK: - v2.0.2 Router Password Persistence & Auto-Login Settings
    @AppStorage("saveRouterPassword") public var saveRouterPassword: Bool = false
    @AppStorage("autoLoginRouter") public var autoLoginRouter: Bool = false

    public var routerPasswordPersistenceMode: RouterPasswordPersistenceMode {
        RouterPasswordPersistenceMode.resolve(
            savePassword: saveRouterPassword,
            autoLogin: autoLoginRouter
        )
    }

    public var shouldPersistAndAutoLoginRouter: Bool {
        routerPasswordPersistenceMode.shouldAutoLogin
    }

    public func setSaveRouterPassword(_ enabled: Bool) {
        saveRouterPassword = enabled
        if !enabled && autoLoginRouter {
            autoLoginRouter = false
        }
        objectWillChange.send()
    }

    public func setAutoLoginRouter(_ enabled: Bool) {
        if enabled && !saveRouterPassword {
            autoLoginRouter = false
        } else {
            autoLoginRouter = enabled
        }
        objectWillChange.send()
    }

    // MARK: - v2.0.0 Mihomo Proxy Control Settings
    @AppStorage("enableProxyControl") public var enableProxyControl: Bool = true
    @AppStorage("mihomoPort") public var mihomoPort: Int = 9090
    @AppStorage("autoCloseConnectionsOnSwitch") public var autoCloseConnectionsOnSwitch: Bool = true
    @AppStorage("menuBarProxyIndicatorStyle") public var menuBarProxyIndicatorStyleRaw: String = MenuBarProxyIndicatorStyle.compactRegionOrMode.rawValue
    @AppStorage("lastActiveProxyMode") public var lastActiveProxyModeRaw: String = MihomoMode.rule.rawValue
    @AppStorage("pinnedProxyGroupsJSON") public var pinnedProxyGroupsJSON: String = ""
    @AppStorage("rememberedSlotCarriersJSON") public var rememberedSlotCarriersJSON: String = ""

    public func rememberedCarriers(for deviceID: String) -> [String: String] {
        allRememberedSlotCarriers()[deviceID] ?? [:]
    }

    public func rememberCarrier(_ carrier: String, forDevice deviceID: String, slotID: String) {
        let trimmed = carrier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "未知运营商", !slotID.isEmpty else { return }
        var all = allRememberedSlotCarriers()
        var devMap = all[deviceID] ?? [:]
        guard devMap[slotID] != trimmed else { return }
        devMap[slotID] = trimmed
        all[deviceID] = devMap
        if let data = try? JSONEncoder().encode(all),
           let str = String(data: data, encoding: .utf8) {
            rememberedSlotCarriersJSON = str
        }
    }

    public func allRememberedSlotCarriers() -> [String: [String: String]] {
        guard !rememberedSlotCarriersJSON.isEmpty,
              let data = rememberedSlotCarriersJSON.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
            return [:]
        }
        return dict
    }

    public var menuBarDisplayStyle: MenuBarDisplayStyle {
        get { MenuBarDisplayStyle(rawValue: menuBarDisplayStyleRaw) ?? .compactWithSpeed }
        set {
            menuBarDisplayStyleRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var menuBarProxyIndicatorStyle: MenuBarProxyIndicatorStyle {
        get { MenuBarProxyIndicatorStyle(rawValue: menuBarProxyIndicatorStyleRaw) ?? .compactRegionOrMode }
        set {
            menuBarProxyIndicatorStyleRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var lastActiveProxyMode: MihomoMode {
        get {
            let parsed = MihomoMode.parse(lastActiveProxyModeRaw)
            return parsed == .direct ? .rule : parsed
        }
        set {
            guard newValue != .direct else { return }
            lastActiveProxyModeRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    public var customPinnedProxyGroups: [String] {
        guard !pinnedProxyGroupsJSON.isEmpty,
              let data = pinnedProxyGroupsJSON.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }

    public func setCustomPinnedProxyGroups(_ groups: [String]) {
        if let data = try? JSONEncoder().encode(groups),
           let str = String(data: data, encoding: .utf8) {
            pinnedProxyGroupsJSON = str
            objectWillChange.send()
        }
    }

    public func togglePinnedProxyGroup(_ groupName: String, currentEffectivePins: [String]) {
        var pins = customPinnedProxyGroups.isEmpty ? currentEffectivePins : customPinnedProxyGroups
        if let idx = pins.firstIndex(of: groupName) {
            pins.remove(at: idx)
        } else {
            pins.insert(groupName, at: 0)
        }
        setCustomPinnedProxyGroups(pins)
    }

    public var customGateways: [String] {
        customGatewaysCSV
            .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == " " })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func addCustomGateway(_ host: String) {
        let cleaned = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleaned.isEmpty else { return }
        var list = customGateways
        if !list.contains(cleaned) {
            list.append(cleaned)
            customGatewaysCSV = list.joined(separator: ",")
            objectWillChange.send()
        }
    }

    public func removeCustomGateway(_ host: String) {
        let list = customGateways.filter { $0 != host }
        customGatewaysCSV = list.joined(separator: ",")
        objectWillChange.send()
    }

    public var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            objectWillChange.send()
            return nil
        } catch {
            objectWillChange.send()
            return "切换开机自启动失败（请确认从 ~/Applications/ZTEBar.app 运行）：\(error.localizedDescription)"
        }
    }
}
