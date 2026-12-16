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

    public var menuBarDisplayStyle: MenuBarDisplayStyle {
        get { MenuBarDisplayStyle(rawValue: menuBarDisplayStyleRaw) ?? .compactWithSpeed }
        set {
            menuBarDisplayStyleRaw = newValue.rawValue
            objectWillChange.send()
        }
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
