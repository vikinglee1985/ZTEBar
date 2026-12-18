import Foundation

public enum MihomoClientError: Error, LocalizedError, Sendable {
    case invalidURL
    case unauthorized
    case httpError(Int, String?)
    case decodingError(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的 Mihomo 接口地址"
        case .unauthorized:
            return "Mihomo API 鉴权失败（请在设置中配置正确的 Secret）"
        case .httpError(let code, let detail):
            if let detail, !detail.isEmpty {
                return "Mihomo 请求失败 (HTTP \(code))：\(detail)"
            }
            return "Mihomo 请求失败 (HTTP \(code))"
        case .decodingError(let msg):
            return "Mihomo 响应解析失败：\(msg)"
        case .networkError(let msg):
            return "无法连接 Mihomo：\(msg)"
        }
    }
}

public actor MihomoAPIClient {
    private let session: URLSession
    private static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#%&+")
        return set
    }()

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 15.0
        config.waitsForConnectivity = false
        // Always bypass system HTTP/SOCKS proxies when talking to router LAN Mihomo API
        config.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: config)
    }

    // MARK: - Probe & Snapshot

    public func fetchSnapshot(host: String, port: Int, secret: String?) async -> MihomoAvailability {
        // 1. Quick version probe
        let version: String
        do {
            let (data, _) = try await request(host: host, port: port, path: "/version", method: "GET", secret: secret, timeout: 1.8)
            let decoded = try JSONDecoder().decode(RawVersionResponse.self, from: data)
            version = decoded.version ?? "mihomo"
        } catch MihomoClientError.unauthorized {
            return .unauthorized
        } catch {
            return .unavailable
        }

        // 2. Fetch configs, proxies, and providers concurrently
        async let configsTask = try? request(host: host, port: port, path: "/configs", method: "GET", secret: secret, timeout: 2.5)
        async let proxiesTask = try? request(host: host, port: port, path: "/proxies", method: "GET", secret: secret, timeout: 3.0)
        async let providersTask = try? request(host: host, port: port, path: "/providers/proxies", method: "GET", secret: secret, timeout: 2.5)

        let (configsResp, proxiesResp, providersResp) = await (configsTask, proxiesTask, providersTask)

        var mode: MihomoMode = .rule
        if let data = configsResp?.0,
           let rawCfg = try? JSONDecoder().decode(RawConfigsResponse.self, from: data) {
            mode = MihomoMode.parse(rawCfg.mode)
        }

        var proxiesByName: [String: MihomoProxyNode] = [:]
        var orderedGroupNames: [String] = []
        if let data = proxiesResp?.0,
           let parsed = Self.parseProxiesResponse(data) {
            proxiesByName = parsed.proxiesByName
            orderedGroupNames = parsed.orderedGroupNames
        }

        var providers: [MihomoProviderInfo] = []
        if let data = providersResp?.0,
           let parsed = Self.parseProvidersResponse(data) {
            providers = parsed
        }

        return .available(MihomoSnapshot(
            host: host,
            port: port,
            version: version,
            mode: mode,
            proxiesByName: proxiesByName,
            orderedGroupNames: orderedGroupNames,
            providers: providers,
            updatedAt: Date()
        ))
    }

    public func testConnection(host: String, port: Int, secret: String?) async -> Result<String, MihomoClientError> {
        do {
            let (data, _) = try await request(host: host, port: port, path: "/version", method: "GET", secret: secret, timeout: 2.5)
            let decoded = try JSONDecoder().decode(RawVersionResponse.self, from: data)
            return .success(decoded.version ?? "mihomo")
        } catch let err as MihomoClientError {
            return .failure(err)
        } catch {
            return .failure(.networkError(error.localizedDescription))
        }
    }

    // MARK: - Control Actions

    public func setMode(
        host: String,
        port: Int,
        secret: String?,
        mode: MihomoMode,
        closeConnections: Bool
    ) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["mode": mode.rawValue])
        _ = try await request(
            host: host,
            port: port,
            path: "/configs",
            method: "PATCH",
            secret: secret,
            body: body,
            timeout: 3.0
        )
        if closeConnections {
            try? await closeAllConnections(host: host, port: port, secret: secret)
        }
    }

    public func selectProxy(
        host: String,
        port: Int,
        secret: String?,
        group: String,
        proxy: String,
        closeConnections: Bool
    ) async throws {
        let encodedGroup = Self.encodePathSegment(group)
        let body = try JSONSerialization.data(withJSONObject: ["name": proxy])
        _ = try await request(
            host: host,
            port: port,
            path: "/proxies/\(encodedGroup)",
            method: "PUT",
            secret: secret,
            body: body,
            timeout: 3.0
        )
        if closeConnections {
            try? await closeAllConnections(host: host, port: port, secret: secret)
        }
    }

    public func testGroupDelay(
        host: String,
        port: Int,
        secret: String?,
        group: String,
        testURL: String = "https://www.gstatic.com/generate_204",
        timeoutMs: Int = 5000
    ) async throws -> [String: Int] {
        let encodedGroup = Self.encodePathSegment(group)
        let encodedURL = testURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? testURL
        let path = "/group/\(encodedGroup)/delay?url=\(encodedURL)&timeout=\(timeoutMs)"
        let (data, _) = try await request(
            host: host,
            port: port,
            path: path,
            method: "GET",
            secret: secret,
            timeout: TimeInterval(timeoutMs) / 1000.0 + 3.0
        )
        if let dict = try? JSONDecoder().decode([String: Int].self, from: data) {
            return dict
        }
        return [:]
    }

    public func testSingleProxyDelay(
        host: String,
        port: Int,
        secret: String?,
        proxyName: String,
        testURL: String = "https://www.gstatic.com/generate_204",
        timeoutMs: Int = 5000
    ) async throws -> Int {
        let encodedName = Self.encodePathSegment(proxyName)
        let encodedURL = testURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? testURL
        let path = "/proxies/\(encodedName)/delay?url=\(encodedURL)&timeout=\(timeoutMs)"
        let (data, _) = try await request(
            host: host,
            port: port,
            path: path,
            method: "GET",
            secret: secret,
            timeout: TimeInterval(timeoutMs) / 1000.0 + 2.0
        )
        let decoded = try JSONDecoder().decode(RawDelayResponse.self, from: data)
        return decoded.delay ?? 0
    }

    public func updateProvider(
        host: String,
        port: Int,
        secret: String?,
        providerName: String
    ) async throws {
        let encoded = Self.encodePathSegment(providerName)
        _ = try await request(
            host: host,
            port: port,
            path: "/providers/proxies/\(encoded)",
            method: "PUT",
            secret: secret,
            timeout: 20.0
        )
    }

    public func closeAllConnections(
        host: String,
        port: Int,
        secret: String?
    ) async throws {
        _ = try await request(
            host: host,
            port: port,
            path: "/connections",
            method: "DELETE",
            secret: secret,
            timeout: 2.5
        )
    }

    // MARK: - Low-Level Request

    private func request(
        host: String,
        port: Int,
        path: String,
        method: String,
        secret: String?,
        body: Data? = nil,
        timeout: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw MihomoClientError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if let secret, !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw MihomoClientError.networkError("无效的 HTTP 响应")
            }
            if http.statusCode == 401 {
                throw MihomoClientError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                let msg = (try? JSONDecoder().decode(RawErrorResponse.self, from: data))?.message
                throw MihomoClientError.httpError(http.statusCode, msg)
            }
            return (data, http)
        } catch let err as MihomoClientError {
            throw err
        } catch {
            throw MihomoClientError.networkError(error.localizedDescription)
        }
    }

    public static func encodePathSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? raw
    }

    // MARK: - JSON Parsing (Static & Testable)

    private struct RawVersionResponse: Decodable {
        let version: String?
    }

    private struct RawConfigsResponse: Decodable {
        let mode: String?
    }

    private struct RawDelayResponse: Decodable {
        let delay: Int?
    }

    private struct RawErrorResponse: Decodable {
        let message: String?
    }

    private struct RawHistoryEntry: Decodable {
        let delay: Int?
    }

    private struct RawProxyItem: Decodable {
        let name: String?
        let type: String?
        let now: String?
        let all: [String]?
        let history: [RawHistoryEntry]?
    }

    private struct RawProxiesResponse: Decodable {
        let proxies: [String: RawProxyItem]
    }

    private struct RawSubscriptionInfo: Decodable {
        let Upload: Int64?
        let Download: Int64?
        let Total: Int64?
        let Expire: Int64?
        let upload: Int64?
        let download: Int64?
        let total: Int64?
        let expire: Int64?

        func toModel() -> MihomoSubscriptionInfo? {
            let u = Upload ?? upload ?? 0
            let d = Download ?? download ?? 0
            let t = Total ?? total ?? 0
            let e = Expire ?? expire
            guard t > 0 || u > 0 || d > 0 || (e ?? 0) > 0 else { return nil }
            return MihomoSubscriptionInfo(upload: u, download: d, total: t, expireTimestamp: e)
        }
    }

    private struct RawProviderItem: Decodable {
        let name: String?
        let vehicleType: String?
        let updatedAt: String?
        let proxies: [RawProxyItem]?
        let subscriptionInfo: RawSubscriptionInfo?
    }

    private struct RawProvidersResponse: Decodable {
        let providers: [String: RawProviderItem]
    }

    public static func parseProxiesResponse(_ data: Data) -> (proxiesByName: [String: MihomoProxyNode], orderedGroupNames: [String])? {
        guard let decoded = try? JSONDecoder().decode(RawProxiesResponse.self, from: data) else {
            return nil
        }

        var map: [String: MihomoProxyNode] = [:]
        for (key, item) in decoded.proxies {
            let name = item.name ?? key
            let rawDelay = item.history?.last?.delay
            let validDelay = (rawDelay ?? 0) > 0 ? rawDelay : nil
            map[name] = MihomoProxyNode(
                name: name,
                type: item.type ?? "Unknown",
                now: item.now,
                all: item.all ?? [],
                latestDelay: validDelay
            )
        }

        let ignoredBuiltin: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"]
        var ordered: [String] = []
        var seen: Set<String> = []

        // Mihomo lists all user-defined proxy groups in config order inside GLOBAL.all
        if let globalAll = map["GLOBAL"]?.all {
            for candidate in globalAll where !ignoredBuiltin.contains(candidate) {
                if let node = map[candidate], node.isGroup, !seen.contains(candidate) {
                    ordered.append(candidate)
                    seen.insert(candidate)
                }
            }
        }

        // Include any remaining groups not listed in GLOBAL.all
        for name in map.keys.sorted() where !seen.contains(name) && !ignoredBuiltin.contains(name) && name != "GLOBAL" {
            if let node = map[name], node.isGroup {
                ordered.append(name)
                seen.insert(name)
            }
        }

        if map["GLOBAL"] != nil {
            ordered.append("GLOBAL")
        }

        return (map, ordered)
    }

    public static func parseProvidersResponse(_ data: Data) -> [MihomoProviderInfo]? {
        guard let decoded = try? JSONDecoder().decode(RawProvidersResponse.self, from: data) else {
            return nil
        }
        var results: [MihomoProviderInfo] = []
        for (key, item) in decoded.providers {
            let vehicle = item.vehicleType ?? "Compatible"
            // Skip synthetic "default" Compatible provider if it has no subscription info
            if key == "default" && vehicle.lowercased() == "compatible" && item.subscriptionInfo == nil {
                continue
            }
            let info = MihomoProviderInfo(
                name: item.name ?? key,
                vehicleType: vehicle,
                nodeCount: item.proxies?.count ?? 0,
                updatedAt: item.updatedAt,
                subscriptionInfo: item.subscriptionInfo?.toModel()
            )
            results.append(info)
        }
        return results.sorted { $0.name < $1.name }
    }
}
