import Foundation

/// Handles ZTE's mixed JSON values where numeric fields may arrive as Int, Double, or String.
public enum FlexibleJSONValue: Decodable, Sendable, Equatable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let v = try? container.decode(Int64.self) {
            self = .int(v)
        } else if let v = try? container.decode(Double.self) {
            self = .double(v)
        } else if let v = try? container.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? container.decode(String.self) {
            self = .string(v)
        } else {
            self = .null
        }
    }

    public var stringValue: String? {
        switch self {
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .int(let i):
            return String(i)
        case .double(let d):
            if d.rounded() == d { return String(Int64(d)) }
            return String(d)
        case .bool(let b):
            return b ? "1" : "0"
        case .null:
            return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(d)
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = Int(trimmed) { return i }
            if let d = Double(trimmed) { return Int(d) }
            return nil
        case .bool(let b): return b ? 1 : 0
        case .null: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int64(d)
        case .string(let s):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = Int64(trimmed) { return i }
            if let d = Double(trimmed) { return Int64(d) }
            return nil
        case .bool(let b): return b ? 1 : 0
        case .null: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case .bool(let b): return b ? 1.0 : 0.0
        case .null: return nil
        }
    }
}

public enum DeviceKind: String, Codable, Sendable, Equatable {
    case u30Air = "U30 Air"
    case f50Pro = "F50 Pro"
    case f50 = "F50"
    case genericZTE = "ZTE 5G"

    public var hasBattery: Bool {
        switch self {
        case .u30Air: return true
        case .f50Pro, .f50: return false
        case .genericZTE: return true
        }
    }

    public var shortLabel: String {
        switch self {
        case .u30Air: return "U30 Air"
        case .f50Pro: return "F50 Pro"
        case .f50: return "F50"
        case .genericZTE: return "ZTE"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .u30Air: return "wifi.router"
        case .f50Pro, .f50: return "antenna.radiowaves.left.and.right"
        case .genericZTE: return "personalhotspot"
        }
    }

    public static func detect(modelName: String?, firmware: String?, hasBatteryField: Bool) -> DeviceKind {
        let combined = "\(modelName ?? "") \(firmware ?? "")".uppercased()
        if combined.contains("U30") {
            return .u30Air
        }
        if combined.contains("F50 PRO") || combined.contains("F50PRO") || combined.contains("F50P") {
            return .f50Pro
        }
        if combined.contains("F50") {
            return .f50
        }
        return hasBatteryField ? .genericZTE : .f50Pro
    }
}

public enum ConnectionMedium: String, Sendable, Equatable {
    case wifi = "Wi-Fi"
    case usb = "USB"
    case unknown = "网络"

    public var sfSymbol: String {
        switch self {
        case .wifi: return "wifi"
        case .usb: return "cable.connector"
        case .unknown: return "network"
        }
    }
}

public enum AuthState: Sendable, Equatable {
    case unauthenticated
    case authenticated
    case invalidPassword(String)
    case accountLocked
}

public struct BatteryMetrics: Sendable, Equatable {
    public let hasBattery: Bool
    public let percent: Int?
    public let isCharging: Bool
    public let isFull: Bool
    public let temperatureLevel: Int?      // ZTE battery_temperature_level (0 normal, 1/2 high)
    public let temperatureCelsius: Double? // Optional numeric °C when firmware reports it

    public var temperatureDescription: String? {
        if let c = temperatureCelsius {
            return String(format: "%.1f°C", c)
        }
        if let level = temperatureLevel {
            switch level {
            case 0: return "正常"
            case 1: return "偏高"
            default: return "过热警告"
            }
        }
        return nil
    }

    public var isOverheating: Bool {
        if let c = temperatureCelsius, c >= 48 { return true }
        if let level = temperatureLevel, level >= 1 { return true }
        return false
    }
}

public struct RFMetrics: Sendable, Equatable {
    public let networkType: String         // e.g. "5G", "5G SA", "5G NSA", "LTE", "4G+"
    public let signalBars: Int             // 0...5
    public let rsrp: Int?                  // dBm (negative, e.g. -92)
    public let sinr: Double?               // dB
    public let rsrq: Double?               // dB
    public let rssi: Int?                  // dBm
    public let band: String?               // e.g. "n78", "B3"
    public let pci: String?                // e.g. "215"
    public let cellID: String?
    public let bandwidth: String?
    public let caStatus: String?

    public var shortNetworkBadge: String {
        let upper = networkType.uppercased()
        if upper.contains("5G") || upper.contains("NR") || upper.contains("ENDC") {
            return "5G"
        }
        if upper.contains("LTE_A") || upper.contains("4G+") || upper.contains("CA") {
            return "4G+"
        }
        if upper.contains("LTE") || upper.contains("4G") {
            return "4G"
        }
        if upper.contains("3G") || upper.contains("WCDMA") || upper.contains("HSPA") {
            return "3G"
        }
        if upper.isEmpty || upper.contains("NO_SERVICE") || upper.contains("LIMITED") {
            return "--"
        }
        return networkType
    }

    public var signalQualityLabel: String {
        guard let rsrp else {
            switch signalBars {
            case 4...5: return "极佳"
            case 3: return "良好"
            case 2: return "一般"
            case 1: return "较弱"
            default: return "无信号"
            }
        }
        switch rsrp {
        case (-80)...0: return "极佳"
        case (-95)...(-81): return "良好"
        case (-108)...(-96): return "一般"
        default: return "较弱"
        }
    }
}

public struct TrafficMetrics: Sendable, Equatable {
    public let uploadBytesPerSec: Int64
    public let downloadBytesPerSec: Int64
    public let sessionTxBytes: Int64?
    public let sessionRxBytes: Int64?
    public let sessionDurationSeconds: Int?
    public let monthlyTxBytes: Int64?
    public let monthlyRxBytes: Int64?
    public let monthlyLimitBytes: Int64?
    public let limitEnabled: Bool

    public var monthlyTotalBytes: Int64? {
        guard monthlyTxBytes != nil || monthlyRxBytes != nil else { return nil }
        return (monthlyTxBytes ?? 0) + (monthlyRxBytes ?? 0)
    }

    public var sessionTotalBytes: Int64? {
        guard sessionTxBytes != nil || sessionRxBytes != nil else { return nil }
        return (sessionTxBytes ?? 0) + (sessionRxBytes ?? 0)
    }

    public var monthlyUsageRatio: Double? {
        guard limitEnabled,
              let limit = monthlyLimitBytes, limit > 0,
              let total = monthlyTotalBytes else { return nil }
        return min(max(Double(total) / Double(limit), 0), 1)
    }
}

public struct StationClient: Identifiable, Sendable, Equatable {
    public var id: String { macAddress.isEmpty ? ipAddress : macAddress }
    public let hostName: String
    public let ipAddress: String
    public let macAddress: String
    public let isWired: Bool
    public let uploadSpeed: Int64?
    public let downloadSpeed: Int64?
}

public struct SMSMessage: Identifiable, Sendable, Equatable {
    public let id: String
    public let number: String
    public let content: String
    public let dateText: String
    public let isUnread: Bool
    public let verificationCode: String?
}

public enum SMSAvailability: Sendable, Equatable {
    case requiresLogin
    case unsupportedByFirmware
    case available(unreadCount: Int, messages: [SMSMessage])
}

public enum StationsAvailability: Sendable, Equatable {
    case requiresLogin(knownCount: Int?)
    case available(totalCount: Int, clients: [StationClient])
}

public struct ZTEDeviceSnapshot: Identifiable, Sendable, Equatable {
    /// Stable device key used for multi-device selection and Keychain credential storage.
    public let id: String
    public let host: String
    public let interfaceName: String?
    public let connectionMedium: ConnectionMedium
    public let kind: DeviceKind
    public let modelName: String
    public let firmwareVersion: String
    public let ssid: String?
    public let carrier: String
    public let simSlot: String?
    public let isRoaming: Bool
    public let isInternetConnected: Bool
    public let pppStatus: String
    public let wanIPv4: String?
    public let authState: AuthState
    public let battery: BatteryMetrics
    public let rf: RFMetrics
    public let traffic: TrafficMetrics
    public let stations: StationsAvailability
    public let sms: SMSAvailability
    public let updatedAt: Date
    public let rawDiagnosticJSON: String

    public var displayTitle: String {
        if !modelName.isEmpty { return modelName }
        return kind.rawValue
    }

    public var adminURL: URL? {
        URL(string: "http://\(host)/index.html")
    }
}

public struct DiscoveredGateway: Hashable, Sendable {
    public let host: String
    public let interfaceName: String?
    public let medium: ConnectionMedium
    public let isDefaultRoute: Bool
}

public enum ByteFormatters {
    public static func formatSpeed(_ bytesPerSecond: Int64) -> String {
        let value = max(0, Double(bytesPerSecond))
        if value < 1024 {
            return String(format: "%.0f B/s", value)
        } else if value < 1024 * 1024 {
            return String(format: "%.1f KB/s", value / 1024)
        } else if value < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB/s", value / (1024 * 1024))
        } else {
            return String(format: "%.2f GB/s", value / (1024 * 1024 * 1024))
        }
    }

    public static func formatCompactSpeed(_ bytesPerSecond: Int64) -> String {
        let value = max(0, Double(bytesPerSecond))
        if value < 1024 {
            return "0K"
        } else if value < 1024 * 1024 {
            return String(format: "%.0fK", value / 1024)
        } else {
            return String(format: "%.1fM", value / (1024 * 1024))
        }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let value = max(0, Double(bytes))
        if value < 1024 {
            return "\(Int64(value)) B"
        } else if value < 1024 * 1024 {
            return String(format: "%.1f KB", value / 1024)
        } else if value < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", value / (1024 * 1024))
        } else {
            return String(format: "%.2f GB", value / (1024 * 1024 * 1024))
        }
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if days > 0 {
            return "\(days)天 \(hours)小时"
        } else if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        } else {
            return String(format: "%02d:%02d", mins, secs)
        }
    }
}
