import Foundation

public enum MihomoMode: String, CaseIterable, Identifiable, Sendable, Equatable {
    case rule = "rule"
    case global = "global"
    case direct = "direct"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rule: return "规则"
        case .global: return "全局"
        case .direct: return "直连"
        }
    }

    public var isProxyEnabled: Bool {
        self != .direct
    }

    public static func parse(_ raw: String?) -> MihomoMode {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "global": return .global
        case "direct": return .direct
        default: return .rule
        }
    }
}

public enum MenuBarProxyIndicatorStyle: String, CaseIterable, Identifiable, Sendable {
    case compactRegionOrMode = "compactRegionOrMode"
    case nonRuleOnly = "nonRuleOnly"
    case hidden = "hidden"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .compactRegionOrMode:
            return "紧凑地区/状态（代理显示国旗，直连显示直连）"
        case .nonRuleOnly:
            return "仅直连/全局提示（规则模式不额外占位）"
        case .hidden:
            return "不在菜单栏显示代理状态"
        }
    }
}

public struct MihomoProxyNode: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let type: String
    public let now: String?
    public let all: [String]
    public let latestDelay: Int?

    public var isGroup: Bool { !all.isEmpty }

    public var isSelectable: Bool {
        type.lowercased() == "selector"
    }

    public var isAutoGroup: Bool {
        let lower = type.lowercased()
        return lower == "urltest" || lower == "fallback" || lower == "loadbalance"
    }
}

public struct MihomoSubscriptionInfo: Sendable, Equatable {
    public let upload: Int64
    public let download: Int64
    public let total: Int64
    public let expireTimestamp: Int64?

    public var usedBytes: Int64 { max(0, upload + download) }
    public var remainingBytes: Int64 { max(0, total - usedBytes) }

    public var usageRatio: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(total), 0), 1)
    }

    public var expireDateText: String? {
        guard let ts = expireTimestamp, ts > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(ts))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

public struct MihomoProviderInfo: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let vehicleType: String
    public let nodeCount: Int
    public let updatedAt: String?
    public let subscriptionInfo: MihomoSubscriptionInfo?

    public var isUpdatable: Bool {
        vehicleType.uppercased() == "HTTP"
    }
}

public struct MihomoSnapshot: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let version: String
    public let mode: MihomoMode
    public let proxiesByName: [String: MihomoProxyNode]
    public let orderedGroupNames: [String]
    public let providers: [MihomoProviderInfo]
    public let updatedAt: Date

    public var webUIURL: URL? {
        URL(string: "http://\(host):\(port)/ui")
    }

    public var selectableGroups: [MihomoProxyNode] {
        orderedGroupNames.compactMap { name in
            guard let node = proxiesByName[name], node.isSelectable else { return nil }
            if name == "GLOBAL" && mode != .global { return nil }
            return node
        }
    }

    public var allGroups: [MihomoProxyNode] {
        orderedGroupNames.compactMap { name in
            guard let node = proxiesByName[name], node.isGroup else { return nil }
            if name == "GLOBAL" && mode != .global { return nil }
            return node
        }
    }

    /// Primary selector group representing the user's main proxy exit.
    public var primaryGroupName: String? {
        if mode == .global, proxiesByName["GLOBAL"] != nil {
            return "GLOBAL"
        }
        let preferredKeywords = ["手动选择", "节点选择", "代理选择", "Proxy", "PROXY", "Select"]
        for kw in preferredKeywords {
            if let match = orderedGroupNames.first(where: { name in
                guard name != "GLOBAL", let node = proxiesByName[name], node.isSelectable else { return false }
                return name.localizedCaseInsensitiveContains(kw)
            }) {
                return match
            }
        }
        return orderedGroupNames.first(where: { name in
            name != "GLOBAL" && (proxiesByName[name]?.isSelectable == true)
        }) ?? (proxiesByName["GLOBAL"] != nil ? "GLOBAL" : nil)
    }

    /// Resolves nested group selections (`🚀 手动选择 -> 🇯🇵 日本节点 -> 日本 01`) safely without cycles.
    public func resolveChain(from startName: String) -> [String] {
        var chain: [String] = [startName]
        var visited: Set<String> = [startName]
        var current = startName

        for _ in 0..<8 {
            guard let node = proxiesByName[current],
                  let next = node.now,
                  !next.isEmpty,
                  !visited.contains(next) else {
                break
            }
            chain.append(next)
            visited.insert(next)
            current = next
        }
        return chain
    }

    public func resolvedExitNode(for groupName: String) -> MihomoProxyNode? {
        let chain = resolveChain(from: groupName)
        guard let leaf = chain.last else { return nil }
        return proxiesByName[leaf]
    }

    public var primaryExitChain: [String] {
        guard let primary = primaryGroupName else { return [] }
        return resolveChain(from: primary)
    }

    public var primaryExitDisplayName: String {
        if mode == .direct {
            return "直连模式"
        }
        return primaryExitChain.last ?? primaryGroupName ?? "未选择"
    }

    public var primaryMenuBarBadge: String? {
        switch mode {
        case .direct:
            return "直连"
        case .global, .rule:
            // Scan from leaf back up the chain to find the most specific region flag
            for name in primaryExitChain.reversed() {
                if let flag = MihomoFlagHelper.extractRegionFlag(from: name) {
                    return mode == .global ? "全\(flag)" : flag
                }
            }
            return mode == .global ? "全局" : "代理"
        }
    }

    /// Default pinned groups for quick access when the user hasn't customized pins yet.
    public static func defaultPinnedGroupNames(from orderedGroups: [String]) -> [String] {
        let keywords = ["手动选择", "节点选择", "ChatGPT", "AI服务", "AI", "YouTube", "GitHub", "Proxy"]
        var picked: [String] = []
        for name in orderedGroups where name != "GLOBAL" {
            if keywords.contains(where: { name.localizedCaseInsensitiveContains($0) }) {
                picked.append(name)
            }
            if picked.count >= 4 { break }
        }
        if picked.isEmpty {
            return Array(orderedGroups.filter { $0 != "GLOBAL" }.prefix(3))
        }
        return picked
    }
}

public enum MihomoAvailability: Sendable, Equatable {
    case disabled
    case unavailable
    case unauthorized
    case available(MihomoSnapshot)

    public var snapshot: MihomoSnapshot? {
        if case .available(let snap) = self { return snap }
        return nil
    }
}

public enum MihomoFlagHelper {
    /// Extracts a regional-indicator flag emoji (e.g. 🇯🇵, 🇭🇰) from a proxy/group name,
    /// or infers one from common Chinese/English region keywords.
    public static func extractRegionFlag(from text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i + 1 < scalars.count {
            let s1 = scalars[i].value
            let s2 = scalars[i + 1].value
            if (0x1F1E6...0x1F1FF).contains(s1) && (0x1F1E6...0x1F1FF).contains(s2) {
                var str = String.UnicodeScalarView()
                str.append(scalars[i])
                str.append(scalars[i + 1])
                return String(str)
            }
            i += 1
        }

        let lower = text.lowercased()
        let regionMap: [(String, String)] = [
            ("香港", "🇭🇰"), ("hong kong", "🇭🇰"), ("hk", "🇭🇰"),
            ("日本", "🇯🇵"), ("japan", "🇯🇵"), ("tokyo", "🇯🇵"), ("osaka", "🇯🇵"),
            ("新加坡", "🇸🇬"), ("狮城", "🇸🇬"), ("singapore", "🇸🇬"),
            ("美国", "🇺🇸"), ("united states", "🇺🇸"), ("usa", "🇺🇸"),
            ("台湾", "🇹🇼"), ("taiwan", "🇹🇼"),
            ("韩国", "🇰🇷"), ("korea", "🇰🇷"),
            ("英国", "🇬🇧"), ("uk", "🇬🇧"),
            ("德国", "🇩🇪"), ("germany", "🇩🇪"),
            ("法国", "🇫🇷"), ("france", "🇫🇷"),
            ("加拿大", "🇨🇦"), ("canada", "🇨🇦"),
            ("澳洲", "🇦🇺"), ("澳大利亚", "🇦🇺"), ("australia", "🇦🇺")
        ]
        for (keyword, flag) in regionMap {
            if lower.contains(keyword) {
                return flag
            }
        }
        return nil
    }
}
