import Foundation

public enum ZTEClientError: Error, LocalizedError, Sendable {
    case invalidURL
    case notAZTEDevice
    case networkError(String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "无效的网关地址"
        case .notAZTEDevice: return "目标网关不是中兴随身 Wi-Fi 设备"
        case .networkError(let msg): return "网络请求失败：\(msg)"
        case .decodingError(let msg): return "响应解析失败：\(msg)"
        }
    }
}

public actor ZTEAPIClient {
    private var sessions: [String: URLSession] = [:]
    /// Tracks which device was last seen on each gateway IP (e.g. U30 Air vs F50 Pro sharing 192.168.0.1)
    /// so switching devices immediately clears stale cookies.
    private var lastDeviceIDByHost: [String: String] = [:]
    /// Prevents hammering ZTE's 5-attempt login lockout after consecutive genuine bad-password responses.
    private var failedPasswordFingerprints: [String: String] = [:]
    private var consecutiveBadPasswordCounts: [String: Int] = [:]
    private var transientRetryAfter: [String: Date] = [:]
    private var lastLoginFailureState: [String: AuthState] = [:]

    public init() {}

    public func clearLoginFailure(for deviceID: String, host: String) {
        failedPasswordFingerprints.removeValue(forKey: deviceID)
        failedPasswordFingerprints.removeValue(forKey: host)
        consecutiveBadPasswordCounts.removeValue(forKey: deviceID)
        consecutiveBadPasswordCounts.removeValue(forKey: host)
        transientRetryAfter.removeValue(forKey: deviceID)
        transientRetryAfter.removeValue(forKey: host)
        lastLoginFailureState.removeValue(forKey: deviceID)
        lastLoginFailureState.removeValue(forKey: host)
    }

    public func clearAllLoginFailures() {
        failedPasswordFingerprints.removeAll()
        consecutiveBadPasswordCounts.removeAll()
        transientRetryAfter.removeAll()
        lastLoginFailureState.removeAll()
    }

    public func resetSession(for host: String) {
        sessions[host]?.invalidateAndCancel()
        sessions.removeValue(forKey: host)
        lastDeviceIDByHost.removeValue(forKey: host)
    }

    private func clearCookies(for host: String) {
        guard let storage = sessions[host]?.configuration.httpCookieStorage,
              let cookies = storage.cookies else { return }
        for cookie in cookies {
            storage.deleteCookie(cookie)
        }
    }

    private func session(for host: String) -> URLSession {
        if let existing = sessions[host] {
            return existing
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 5.0
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.httpCookieStorage = HTTPCookieStorage()
        config.waitsForConnectivity = false
        // Bypass macOS system HTTP/SOCKS proxies so local LAN gateway (192.168.0.1) is always reached directly.
        config.connectionProxyDictionary = [:]
        let newSession = URLSession(configuration: config)
        sessions[host] = newSession
        return newSession
    }

    /// Probes a gateway and returns a full snapshot if it is a ZTE hotspot (U30 Air / F50 Pro / compatible).
    public func probeAndFetch(
        gateway: DiscoveredGateway,
        rememberedCarriersLookup: @Sendable (_ deviceID: String) -> [String: String] = { _ in [:] },
        passwordLookup: @Sendable (_ deviceID: String, _ host: String) -> String?
    ) async -> ZTEDeviceSnapshot? {
        let host = gateway.host

        // Step 1: Unauthenticated status & identity query (`ko` + identity + LD/RD)
        let unauthCmds = [
            "model_name", "cr_version", "wa_inner_version", "hardware_version",
            "LD", "RD", "loginfo",
            "mc_modem_main_state", "ppp_status", "sim_slot", "sim_pin_status",
            "dual_sim_support", "dual_sim_smart_switch",
            "is_support_psim", "is_support_esim_cm", "is_support_esim_ct", "is_support_esim_cu",
            "network_type", "network_provider", "network_provider_fullname",
            "network_signalbar", "signalbar", "network_simcard_roam",
            "Z5g_rsrp", "network_lte_rsrp", "network_rscp", "lte_rssi", "network_rssi",
            "battery_charging", "battery_value", "battery_vol_percent", "battery_pers",
            "flux_realtime_tx_thrpt", "flux_realtime_rx_thrpt",
            "wifi_chip1_ssid1_ssid", "wifi_chip2_ssid1_ssid"
        ]

        guard var merged = try? await getCmdMap(host: host, cmds: unauthCmds, timeout: 2.2) else {
            return nil
        }

        // Verify this really is a ZTE goform router
        let hasZTESignature = merged["model_name"]?.stringValue != nil
            || merged["wa_inner_version"]?.stringValue != nil
            || merged["cr_version"]?.stringValue != nil
            || merged["mc_modem_main_state"]?.stringValue != nil
            || merged["ppp_status"]?.stringValue != nil
        guard hasZTESignature else {
            return nil
        }

        let modelName = merged["model_name"]?.stringValue ?? ""
        let waInner = merged["wa_inner_version"]?.stringValue ?? ""
        let crVersion = merged["cr_version"]?.stringValue ?? ""
        let firmware = !waInner.isEmpty ? waInner : crVersion
        let ssid24 = merged["wifi_chip1_ssid1_ssid"]?.stringValue
        let ssid5 = merged["wifi_chip2_ssid1_ssid"]?.stringValue
        let primarySSID = ssid24 ?? ssid5

        let hasBatteryValue = merged["battery_vol_percent"]?.intValue != nil
            || merged["battery_value"]?.intValue != nil
        let kind = DeviceKind.detect(modelName: modelName, firmware: firmware, hasBatteryField: hasBatteryValue)

        let stableSuffix = primarySSID ?? host
        let deviceID = "\(kind.shortLabel)-\(stableSuffix)"

        // If a different physical device now occupies this gateway IP (e.g. switched U30 Air <-> F50 Pro on 192.168.0.1),
        // flush stale cookies and reset any cached login failure state immediately.
        if let previousID = lastDeviceIDByHost[host], previousID != deviceID {
            clearCookies(for: host)
            clearLoginFailure(for: deviceID, host: host)
        }
        lastDeviceIDByHost[host] = deviceID

        // Step 1b: Fetch Unisoc/ZXIC ZTE RF details (`network_information,Lte_ca_status`) — works even unauthenticated on U30 Air / F50 Pro
        if let netInfo = try? await getCmdMap(host: host, cmds: ["network_information", "Lte_ca_status"], timeout: 2.2) {
            for (k, v) in netInfo {
                // Preserve human-readable `network_type` (e.g. "5G") instead of numeric enum (e.g. 20)
                if k == "network_type", merged["network_type"]?.stringValue != nil {
                    continue
                }
                merged[k] = v
            }
        }

        // Step 2: Check authentication state & attempt login if password is stored in Keychain
        var authState: AuthState = (merged["loginfo"]?.stringValue == "ok") ? .authenticated : .unauthenticated

        if authState != .authenticated, let password = passwordLookup(deviceID, host), !password.isEmpty {
            let fingerprint = CryptoHelpers.sha256Upper(password)
            if failedPasswordFingerprints[deviceID] == fingerprint {
                authState = lastLoginFailureState[deviceID] ?? .invalidPassword("后台密码错误")
            } else if let retryAfter = transientRetryAfter[deviceID], Date() < retryAfter {
                authState = lastLoginFailureState[deviceID] ?? .unauthenticated
            } else {
                let loginResult = await performLogin(
                    host: host,
                    password: password,
                    ld: merged["LD"]?.stringValue ?? "",
                    rd: merged["RD"]?.stringValue ?? "",
                    waInnerVersion: waInner,
                    crVersion: crVersion
                )
                authState = loginResult
                switch loginResult {
                case .authenticated:
                    clearLoginFailure(for: deviceID, host: host)
                case .accountLocked:
                    failedPasswordFingerprints[deviceID] = fingerprint
                    lastLoginFailureState[deviceID] = loginResult
                case .invalidPassword(let reason):
                    lastLoginFailureState[deviceID] = loginResult
                    if reason == "后台密码错误" {
                        let count = (consecutiveBadPasswordCounts[deviceID] ?? 0) + 1
                        consecutiveBadPasswordCounts[deviceID] = count
                        // Require 2 consecutive verified bad-password responses before latching,
                        // preventing a single transient Wi-Fi switch race from permanently blocking login.
                        if count >= 2 {
                            failedPasswordFingerprints[deviceID] = fingerprint
                        } else {
                            transientRetryAfter[deviceID] = Date().addingTimeInterval(3)
                        }
                    } else {
                        // Transient failure (e.g. duplicateUser / session conflict / booting): brief cooldown, never permanent latch
                        transientRetryAfter[deviceID] = Date().addingTimeInterval(12)
                    }
                case .unauthenticated:
                    break
                }
            }
        }

        // Step 3: Authenticated deep queries (traffic, temp, RF, stations, SMS)
        var stationsResult: StationsAvailability = .requiresLogin(knownCount: nil)
        var smsResult: SMSAvailability = .requiresLogin

        if authState == .authenticated {
            let authStatusCmds = [
                "battery_temperature_level", "is_charging_expired",
                "zte_device_temp", "device_temp", "cpu_temp", "temp_value",
                "wifi_access_sta_num", "wifi_chip1_ssid1_access_sta_num", "wifi_chip2_ssid1_access_sta_num",
                "flux_realtime_tx_bytes", "flux_realtime_rx_bytes", "flux_realtime_time",
                "flux_monthly_rx_bytes", "flux_monthly_tx_bytes", "flux_monthly_time",
                "flux_data_volume_limit_switch", "flux_data_volume_limit_size",
                "flux_data_volume_limit_unit", "flux_data_volume_alert_percent",
                "wan_ipaddr", "lan_ipaddr", "mac_address",
                "sms_dev_unread_num", "sms_sim_unread_num", "sms_unread_num"
            ]
            if let authMap = try? await getCmdMap(host: host, cmds: authStatusCmds, timeout: 3.0) {
                for (k, v) in authMap { merged[k] = v }
            }

            let rfCmds = [
                "Z5g_rsrp", "Z5g_SINR", "Z5g_snr", "Z5g_rsrq", "Z5g_rssi",
                "network_Z5g_PCI", "network_Z5g_CELLINFO_band", "nr5g_action_band",
                "nr5g_nsa_bandwidth", "network_Z5g_CELL_ID",
                "network_lte_rsrp", "network_sinr", "lte_rsrq", "lte_rssi",
                "network_Z_PCI", "lte_pci", "network_ZCELLINFO_band", "wan_active_band",
                "network_lte_ca_pcell_band", "wan_lte_ca", "Lte_ca_status",
                "bandwidth", "network_cell_id"
            ]
            if let rfMap = try? await getCmdMap(host: host, cmds: rfCmds, timeout: 3.0) {
                for (k, v) in rfMap { merged[k] = v }
            }

            let clients = await fetchStations(host: host)
            let reportedCount = merged["wifi_access_sta_num"]?.intValue
                ?? ((merged["wifi_chip1_ssid1_access_sta_num"]?.intValue ?? 0) + (merged["wifi_chip2_ssid1_access_sta_num"]?.intValue ?? 0))
            stationsResult = .available(totalCount: max(clients.count, reportedCount), clients: clients)

            smsResult = await fetchSMS(host: host, mergedStatus: merged)
        } else {
            let knownCount = merged["wifi_access_sta_num"]?.intValue
            stationsResult = .requiresLogin(knownCount: knownCount)
            smsResult = .requiresLogin
        }

        return buildSnapshot(
            deviceID: deviceID,
            gateway: gateway,
            kind: kind,
            modelName: modelName,
            firmware: firmware,
            ssid: primarySSID,
            authState: authState,
            merged: merged,
            stations: stationsResult,
            sms: smsResult,
            rememberedCarriers: rememberedCarriersLookup(deviceID)
        )
    }

    /// Explicit login verification used from the Settings UI ("测试并保存密码").
    public func testLogin(host: String, password: String) async -> AuthState {
        let preCmds = ["LD", "RD", "wa_inner_version", "cr_version", "loginfo"]
        guard let map = try? await getCmdMap(host: host, cmds: preCmds, timeout: 3.0) else {
            return .invalidPassword("无法连接到 \(host)")
        }
        let result = await performLogin(
            host: host,
            password: password,
            ld: map["LD"]?.stringValue ?? "",
            rd: map["RD"]?.stringValue ?? "",
            waInnerVersion: map["wa_inner_version"]?.stringValue ?? "",
            crVersion: map["cr_version"]?.stringValue ?? ""
        )
        return result
    }

    // MARK: - Login Flow

    private func performLogin(
        host: String,
        password: String,
        ld: String,
        rd: String,
        waInnerVersion: String,
        crVersion: String
    ) async -> AuthState {
        // Clear any leftover session cookies from a previous router or expired session before logging in.
        clearCookies(for: host)

        // Fetch a fresh LD immediately prior to LOGIN (matching ZTE official `service.js`: `T_({nv:"LD"}).LD`).
        // Note: ZTE official `service.js` explicitly omits `AD` on `LOGIN`.
        let freshLD: String
        if let ldMap = try? await getCmdMap(host: host, cmds: ["LD"], timeout: 2.5),
           let latest = ldMap["LD"]?.stringValue, !latest.isEmpty {
            freshLD = latest
        } else {
            freshLD = ld
        }

        // Primary: ZTE SHA256 v2 (used by U30 Air B33 & F50 Pro B28) when LD is present
        if !freshLD.isEmpty {
            let hashed = CryptoHelpers.loginPasswordSHA256V2(password: password, ld: freshLD)
            let res = await postLogin(host: host, encodedPassword: hashed)
            if res == .authenticated || res == .accountLocked {
                return res
            }
            if case .invalidPassword = res {
                return res
            }
        }

        // Fallback for older firmware without LD: try Base64 first, then SHA256(Base64)
        let b64Result = await postLogin(host: host, encodedPassword: CryptoHelpers.base64Encode(password))
        if b64Result == .authenticated {
            return .authenticated
        }
        return await postLogin(host: host, encodedPassword: CryptoHelpers.loginPasswordSHA256V1(password: password))
    }

    private func postLogin(host: String, encodedPassword: String) async -> AuthState {
        guard let url = URL(string: "http://\(host)/goform/goform_set_cmd_process") else {
            return .invalidPassword("无效的网关地址")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 3.5
        request.setValue("http://\(host)/index.html", forHTTPHeaderField: "Referer")
        request.setValue("http://\(host)", forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")

        let items = [
            URLQueryItem(name: "isTest", value: "false"),
            URLQueryItem(name: "goformId", value: "LOGIN"),
            URLQueryItem(name: "password", value: encodedPassword)
        ]
        var comps = URLComponents()
        comps.queryItems = items
        request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, _) = try await session(for: host).data(for: request)
            guard let map = try? JSONDecoder().decode([String: FlexibleJSONValue].self, from: data) else {
                return .invalidPassword("登录响应格式异常")
            }
            let code = map["result"]?.stringValue ?? ""
            switch code {
            case "0", "4":
                return .authenticated
            case "3":
                return .invalidPassword("后台密码错误")
            case "2":
                return .invalidPassword("已有其他会话登录冲突")
            case "5":
                return .accountLocked
            default:
                return .invalidPassword("登录失败（代码 \(code.isEmpty ? "未知" : code)）")
            }
        } catch {
            return .unauthenticated
        }
    }

    // MARK: - Stations & SMS

    private struct RawStationEntry: Decodable {
        let mac_addr: String?
        let hostname: String?
        let ip_addr: String?
        let ULSpeed: FlexibleJSONValue?
        let DLSpeed: FlexibleJSONValue?
    }

    private struct RawStationResponse: Decodable {
        let station_list: [RawStationEntry]?
        let lan_station_list: [RawStationEntry]?
    }

    private func fetchStations(host: String) async -> [StationClient] {
        var results: [StationClient] = []
        var seenMACs: Set<String> = []

        if let data = try? await getRaw(host: host, query: "isTest=false&cmd=station_list", timeout: 2.5),
           let resp = try? JSONDecoder().decode(RawStationResponse.self, from: data),
           let list = resp.station_list {
            for item in list {
                let mac = (item.mac_addr ?? "").uppercased()
                if !mac.isEmpty { seenMACs.insert(mac) }
                results.append(StationClient(
                    hostName: (item.hostname?.isEmpty == false ? item.hostname! : "未知设备"),
                    ipAddress: item.ip_addr ?? "",
                    macAddress: mac,
                    isWired: false,
                    uploadSpeed: item.ULSpeed?.int64Value,
                    downloadSpeed: item.DLSpeed?.int64Value
                ))
            }
        }

        if let data = try? await getRaw(host: host, query: "isTest=false&cmd=lan_station_list", timeout: 2.5),
           let resp = try? JSONDecoder().decode(RawStationResponse.self, from: data),
           let list = resp.lan_station_list ?? resp.station_list {
            for item in list {
                let mac = (item.mac_addr ?? "").uppercased()
                if !mac.isEmpty && seenMACs.contains(mac) { continue }
                if !mac.isEmpty { seenMACs.insert(mac) }
                results.append(StationClient(
                    hostName: (item.hostname?.isEmpty == false ? item.hostname! : "USB/有线设备"),
                    ipAddress: item.ip_addr ?? "",
                    macAddress: mac,
                    isWired: true,
                    uploadSpeed: item.ULSpeed?.int64Value,
                    downloadSpeed: item.DLSpeed?.int64Value
                ))
            }
        }

        return results
    }

    private struct RawSMSEntry: Decodable {
        let id: FlexibleJSONValue?
        let number: String?
        let content: String?
        let date: String?
        let tag: FlexibleJSONValue?
    }

    private struct RawSMSResponse: Decodable {
        let messages: [RawSMSEntry]?
    }

    private func fetchSMS(host: String, mergedStatus: [String: FlexibleJSONValue]) async -> SMSAvailability {
        let devUnread = mergedStatus["sms_dev_unread_num"]?.intValue
        let simUnread = mergedStatus["sms_sim_unread_num"]?.intValue
        let genericUnread = mergedStatus["sms_unread_num"]?.intValue

        let query = "isTest=false&cmd=sms_data_total&page=0&data_per_page=30&mem_store=1&tags=10&order_by=order+by+id+desc"
        guard let data = try? await getRaw(host: host, query: query, timeout: 2.5),
              let resp = try? JSONDecoder().decode(RawSMSResponse.self, from: data),
              let rawMessages = resp.messages else {
            if let unread = devUnread ?? genericUnread {
                return .available(unreadCount: unread + (simUnread ?? 0), messages: [])
            }
            return .unsupportedByFirmware
        }

        let decoded: [SMSMessage] = rawMessages.compactMap { entry in
            let id = entry.id?.stringValue ?? UUID().uuidString
            let number = entry.number ?? "未知号码"
            let text = CryptoHelpers.decodeSMSContent(entry.content ?? "")
            let dateStr = CryptoHelpers.formatZTESMSDate(entry.date ?? "")
            let isUnread = entry.tag?.stringValue == "1"
            let otp = CryptoHelpers.extractVerificationCode(from: text)
            return SMSMessage(
                id: id,
                number: number,
                content: text,
                dateText: dateStr,
                isUnread: isUnread,
                verificationCode: otp
            )
        }

        let computedUnread = decoded.filter(\.isUnread).count
        let unreadCount = devUnread ?? genericUnread ?? computedUnread
        return .available(unreadCount: max(unreadCount, computedUnread), messages: decoded)
    }

    // MARK: - SIM / Network Switch Actions

    public func setSimSlot(host: String, slot: String, password: String?) async throws {
        let response = try await postAuthenticatedCommand(
            host: host,
            goformId: "SET_SIM_SLOT",
            extraItems: [("sim_slot", slot)],
            password: password,
            timeout: 6.0
        )
        guard response["result"]?.stringValue == "success" else {
            throw ZTEClientError.networkError("切换 SIM 卡失败（\(response["result"]?.stringValue ?? "未知响应")）")
        }
    }

    public func setDualSimSmartSwitch(host: String, enabled: Bool, password: String?) async throws {
        let response = try await postAuthenticatedCommand(
            host: host,
            goformId: "SET_DUAL_SIM_SMART_SWITCH",
            extraItems: [("dual_sim_smart_switch", enabled ? "1" : "0")],
            password: password,
            timeout: 5.0
        )
        guard response["result"]?.stringValue == "success" else {
            throw ZTEClientError.networkError("更新智能切卡设置失败（\(response["result"]?.stringValue ?? "未知响应")）")
        }
    }

    // MARK: - SMS Actions (Mark Read, Delete, Send)

    public func markSMSRead(host: String, ids: [String], password: String?) async throws {
        let cleanedIDs = ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedIDs.isEmpty else { return }

        let msgIDParam = cleanedIDs.joined(separator: ";") + ";"
        let response = try await postAuthenticatedCommand(
            host: host,
            goformId: "SET_MSG_READ",
            extraItems: [
                ("msg_id", msgIDParam),
                ("tag", "0")
            ],
            password: password
        )
        guard response["result"]?.stringValue == "success" else {
            throw ZTEClientError.networkError("标记已读失败（\(response["result"]?.stringValue ?? "未知响应")）")
        }
    }

    public func deleteSMS(host: String, ids: [String], password: String?) async throws {
        let cleanedIDs = ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedIDs.isEmpty else { return }

        let msgIDParam = cleanedIDs.joined(separator: ";") + ";"
        let response = try await postAuthenticatedCommand(
            host: host,
            goformId: "DELETE_SMS",
            extraItems: [
                ("msg_id", msgIDParam),
                ("notCallback", "true")
            ],
            password: password
        )
        guard response["result"]?.stringValue == "success" else {
            throw ZTEClientError.networkError("删除短信失败（\(response["result"]?.stringValue ?? "未知响应")）")
        }

        try await pollSMSCommandStatus(host: host, smsCmd: 6, maxAttempts: 10, failureMessage: "设备删除短信失败，请重试")
    }

    public func sendSMS(
        host: String,
        number: String,
        message: String,
        simSlot: String?,
        password: String?
    ) async throws {
        let cleanedNumber = number.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedNumber.isEmpty else {
            throw ZTEClientError.networkError("请输入收件人号码")
        }
        guard !cleanedMessage.isEmpty else {
            throw ZTEClientError.networkError("请输入短信内容")
        }

        let encodeType = CryptoHelpers.smsEncodeType(for: cleanedMessage)
        let encodedBody = CryptoHelpers.encodeSMSMessage(cleanedMessage)
        let smsTime = CryptoHelpers.formatZTESendSMSTime()

        var items: [(String, String)] = [
            ("notCallback", "true"),
            ("Number", cleanedNumber),
            ("sms_time", smsTime),
            ("MessageBody", encodedBody),
            ("ID", "-1"),
            ("encode_type", encodeType)
        ]
        if let simSlot, !simSlot.isEmpty {
            items.append(("sim_slot", simSlot))
        }

        let response = try await postAuthenticatedCommand(
            host: host,
            goformId: "SEND_SMS",
            extraItems: items,
            password: password,
            timeout: 5.0
        )
        guard response["result"]?.stringValue == "success" else {
            throw ZTEClientError.networkError("提交发送短信失败（\(response["result"]?.stringValue ?? "未知响应")）")
        }

        // Wait 1s before polling, matching ZTE service.js (`setTimeout(..., 1000)`)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        try await pollSMSCommandStatus(host: host, smsCmd: 4, maxAttempts: 15, failureMessage: "短信发送失败，请检查信号或 SIM 卡状态")
    }

    private func pollSMSCommandStatus(
        host: String,
        smsCmd: Int,
        maxAttempts: Int,
        failureMessage: String
    ) async throws {
        let query = "cmd=sms_cmd_status_info&sms_cmd=\(smsCmd)&isTest=false"
        for _ in 0..<maxAttempts {
            if let data = try? await getRaw(host: host, query: query, timeout: 3.0),
               let map = try? JSONDecoder().decode([String: FlexibleJSONValue].self, from: data) {
                let status = map["sms_cmd_status_result"]?.stringValue ?? ""
                if status == "3" {
                    return
                }
                if status == "2" {
                    throw ZTEClientError.networkError(failureMessage)
                }
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
    }

    private func postAuthenticatedCommand(
        host: String,
        goformId: String,
        extraItems: [(String, String)],
        password: String?,
        timeout: TimeInterval = 4.0
    ) async throws -> [String: FlexibleJSONValue] {
        // Fetch fresh RD, version strings, and login status
        var preMap = try await getCmdMap(
            host: host,
            cmds: ["LD", "RD", "wa_inner_version", "cr_version", "loginfo"],
            timeout: 3.0
        )

        if preMap["loginfo"]?.stringValue != "ok" {
            guard let password, !password.isEmpty else {
                throw ZTEClientError.networkError("后台登录会话已过期或未登录，请在设置中登录")
            }
            let auth = await performLogin(
                host: host,
                password: password,
                ld: preMap["LD"]?.stringValue ?? "",
                rd: preMap["RD"]?.stringValue ?? "",
                waInnerVersion: preMap["wa_inner_version"]?.stringValue ?? "",
                crVersion: preMap["cr_version"]?.stringValue ?? ""
            )
            guard auth == .authenticated else {
                throw ZTEClientError.networkError("后台鉴权失败，请检查设置中的密码")
            }
            // Fetch fresh RD after login
            preMap = try await getCmdMap(
                host: host,
                cmds: ["RD", "wa_inner_version", "cr_version"],
                timeout: 3.0
            )
        }

        let rd = preMap["RD"]?.stringValue ?? ""
        let waInner = preMap["wa_inner_version"]?.stringValue ?? ""
        let crVersion = preMap["cr_version"]?.stringValue ?? ""

        var items: [(String, String)] = [
            ("isTest", "false"),
            ("goformId", goformId)
        ]
        items.append(contentsOf: extraItems)

        if !rd.isEmpty && (!waInner.isEmpty || !crVersion.isEmpty) {
            let ad = CryptoHelpers.computeAD(waInnerVersion: waInner, crVersion: crVersion, rd: rd)
            items.append(("AD", ad))
        }

        guard let url = URL(string: "http://\(host)/goform/goform_set_cmd_process") else {
            throw ZTEClientError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("http://\(host)/index.html", forHTTPHeaderField: "Referer")
        request.setValue("http://\(host)", forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = formURLEncoded(items)

        let (data, response) = try await session(for: host).data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ZTEClientError.networkError("HTTP \(http.statusCode)")
        }
        guard let map = try? JSONDecoder().decode([String: FlexibleJSONValue].self, from: data) else {
            throw ZTEClientError.decodingError("无法解析设备返回的 JSON")
        }
        return map
    }

    private func formURLEncoded(_ items: [(String, String)]) -> Data? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = items.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return encoded.data(using: .utf8)
    }

    // MARK: - Low-Level HTTP

    private func getCmdMap(host: String, cmds: [String], timeout: TimeInterval) async throws -> [String: FlexibleJSONValue] {
        let cmdJoined = cmds.joined(separator: ",")
        let query = "isTest=false&cmd=\(cmdJoined)&multi_data=1"
        let data = try await getRaw(host: host, query: query, timeout: timeout)
        return try JSONDecoder().decode([String: FlexibleJSONValue].self, from: data)
    }

    private func getRaw(host: String, query: String, timeout: TimeInterval) async throws -> Data {
        guard let url = URL(string: "http://\(host)/goform/goform_get_cmd_process?\(query)") else {
            throw ZTEClientError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("http://\(host)/index.html", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await session(for: host).data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ZTEClientError.networkError("HTTP \(http.statusCode)")
        }
        return data
    }

    // MARK: - Snapshot Builder

    private func buildSnapshot(
        deviceID: String,
        gateway: DiscoveredGateway,
        kind: DeviceKind,
        modelName: String,
        firmware: String,
        ssid: String?,
        authState: AuthState,
        merged: [String: FlexibleJSONValue],
        stations: StationsAvailability,
        sms: SMSAvailability,
        rememberedCarriers: [String: String]
    ) -> ZTEDeviceSnapshot {
        let carrier = merged["network_provider_fullname"]?.stringValue
            ?? merged["network_provider"]?.stringValue
            ?? "未知运营商"
        let simSlot = merged["sim_slot"]?.stringValue
        let simSwitch = SIMSwitchInfo.build(
            dualSimSupport: merged["dual_sim_support"]?.stringValue,
            simSlot: simSlot,
            smartSwitch: merged["dual_sim_smart_switch"]?.stringValue,
            supportPSim: merged["is_support_psim"]?.stringValue,
            supportESimCM: merged["is_support_esim_cm"]?.stringValue,
            supportESimCT: merged["is_support_esim_ct"]?.stringValue,
            supportESimCU: merged["is_support_esim_cu"]?.stringValue,
            deviceKind: kind,
            currentCarrier: carrier,
            rememberedCarriers: rememberedCarriers
        )
        let isRoaming = merged["network_simcard_roam"]?.stringValue == "1"
        let pppStatus = merged["ppp_status"]?.stringValue ?? "ppp_disconnected"
        let isInternetConnected = pppStatus.contains("connected") && !pppStatus.contains("disconnected")

        // Battery & Temperature
        let rawBatteryPercent = merged["battery_vol_percent"]?.intValue ?? merged["battery_value"]?.intValue
        let hasBattery = kind.hasBattery && rawBatteryPercent != nil
        let chargingCode = merged["battery_charging"]?.stringValue ?? "0"
        let isCharging = chargingCode == "1" || chargingCode == "2"
        let isFull = (rawBatteryPercent == 100 && isCharging) || chargingCode == "2"
        let tempLevel = merged["battery_temperature_level"]?.intValue
        let tempCelsius = merged["zte_device_temp"]?.doubleValue
            ?? merged["device_temp"]?.doubleValue
            ?? merged["cpu_temp"]?.doubleValue
            ?? merged["temp_value"]?.doubleValue

        let battery = BatteryMetrics(
            hasBattery: hasBattery,
            percent: hasBattery ? rawBatteryPercent : nil,
            isCharging: isCharging,
            isFull: isFull,
            temperatureLevel: tempLevel,
            temperatureCelsius: tempCelsius
        )

        // RF Metrics
        let networkType = merged["network_type"]?.stringValue ?? ""
        let is5G = networkType.uppercased().contains("5G")
            || networkType.uppercased().contains("NR")
            || networkType.uppercased().contains("ENDC")

        let signalBars = min(5, max(0, merged["network_signalbar"]?.intValue ?? merged["signalbar"]?.intValue ?? 0))

        let rsrpKeys = is5G
            ? ["nr_rsrp", "Nr_signal_strength", "Z5g_rsrp", "Lte_signal_strength", "network_lte_rsrp"]
            : ["Lte_signal_strength", "network_lte_rsrp", "nr_rsrp", "Nr_signal_strength", "Z5g_rsrp", "wcdma_signal_strength", "network_rscp"]
        let rsrp = normalizeSignalDBm(firstInt(in: merged, keys: rsrpKeys))

        let sinrKeys = is5G
            ? ["Nr_snr", "Z5g_SINR", "Z5g_snr", "Lte_snr", "network_sinr"]
            : ["Lte_snr", "network_sinr", "Nr_snr", "Z5g_SINR", "Z5g_snr", "wcdma_snr"]
        let sinr = normalizeValidDouble(firstDouble(in: merged, keys: sinrKeys))

        let rsrqKeys = is5G
            ? ["nr_rsrq", "Z5g_rsrq", "lte_rsrq"]
            : ["lte_rsrq", "nr_rsrq", "Z5g_rsrq"]
        let rsrq = normalizeValidDouble(firstDouble(in: merged, keys: rsrqKeys))

        let rssiKeys = is5G
            ? ["nr_rssi", "Z5g_rssi", "lte_rssi", "network_rssi"]
            : ["lte_rssi", "network_rssi", "nr_rssi", "Z5g_rssi"]
        let rssi = normalizeSignalDBm(firstInt(in: merged, keys: rssiKeys))

        let band: String?
        if is5G {
            band = formatNumericBand(merged["Nr_bands"]?.stringValue, prefix: "N")
                ?? firstCleanBand(in: merged, keys: ["network_Z5g_CELLINFO_band", "nr5g_action_band"])
                ?? formatNumericBand(merged["Lte_bands"]?.stringValue, prefix: "B")
                ?? firstCleanBand(in: merged, keys: ["wan_active_band", "network_ZCELLINFO_band"])
        } else {
            band = formatNumericBand(merged["Lte_bands"]?.stringValue, prefix: "B")
                ?? firstCleanBand(in: merged, keys: ["wan_active_band", "network_ZCELLINFO_band", "network_lte_ca_pcell_band"])
                ?? formatNumericBand(merged["wcdma_bands"]?.stringValue, prefix: "B")
        }

        let pciKeys = is5G
            ? ["Nr_pci", "network_Z5g_PCI", "Lte_pci", "lte_pci", "network_Z_PCI"]
            : ["Lte_pci", "lte_pci", "network_Z_PCI", "wcdma_pci"]
        let pci = firstNonZero(in: merged, keys: pciKeys)

        let cellIDKeys = is5G
            ? ["Nr_cell_id", "network_Z5g_CELL_ID", "Lte_cell_id", "network_cell_id"]
            : ["Lte_cell_id", "network_cell_id", "wcdma_cell_id"]
        let cellID = firstNonZero(in: merged, keys: cellIDKeys)

        let bwKHz = firstDouble(in: merged, keys: is5G ? ["Nr_band_widths", "Lte_bands_widths"] : ["Lte_bands_widths", "Nr_band_widths"])
        let bandwidth = formatBandwidthKHz(bwKHz)
            ?? firstNonZero(in: merged, keys: ["nr5g_nsa_bandwidth", "bandwidth"])
        let caStatus = merged["Lte_ca_status"]?.stringValue ?? merged["wan_lte_ca"]?.stringValue

        let rf = RFMetrics(
            networkType: networkType,
            signalBars: signalBars,
            rsrp: rsrp,
            sinr: sinr,
            rsrq: rsrq,
            rssi: rssi,
            band: band,
            pci: pci,
            cellID: cellID,
            bandwidth: bandwidth,
            caStatus: caStatus
        )

        // Traffic Metrics
        let upSpeed = max(0, merged["flux_realtime_tx_thrpt"]?.int64Value ?? 0)
        let downSpeed = max(0, merged["flux_realtime_rx_thrpt"]?.int64Value ?? 0)
        let sessionTx = merged["flux_realtime_tx_bytes"]?.int64Value
        let sessionRx = merged["flux_realtime_rx_bytes"]?.int64Value
        let sessionTime = merged["flux_realtime_time"]?.intValue
        let monthlyTx = merged["flux_monthly_tx_bytes"]?.int64Value
        let monthlyRx = merged["flux_monthly_rx_bytes"]?.int64Value
        let limitEnabled = merged["flux_data_volume_limit_switch"]?.stringValue == "1"
        let monthlyLimitBytes = parseMonthlyLimitBytes(
            sizeRaw: merged["flux_data_volume_limit_size"]?.stringValue,
            unitRaw: merged["flux_data_volume_limit_unit"]?.stringValue
        )

        let traffic = TrafficMetrics(
            uploadBytesPerSec: upSpeed,
            downloadBytesPerSec: downSpeed,
            sessionTxBytes: sessionTx,
            sessionRxBytes: sessionRx,
            sessionDurationSeconds: sessionTime,
            monthlyTxBytes: monthlyTx,
            monthlyRxBytes: monthlyRx,
            monthlyLimitBytes: monthlyLimitBytes,
            limitEnabled: limitEnabled
        )

        let diagnosticJSON = formatDiagnosticJSON(merged)

        return ZTEDeviceSnapshot(
            id: deviceID,
            host: gateway.host,
            interfaceName: gateway.interfaceName,
            connectionMedium: gateway.medium,
            kind: kind,
            modelName: modelName.isEmpty ? kind.rawValue : modelName,
            firmwareVersion: firmware,
            ssid: ssid,
            carrier: carrier,
            simSlot: simSlot,
            simSwitch: simSwitch,
            isRoaming: isRoaming,
            isInternetConnected: isInternetConnected,
            pppStatus: pppStatus,
            wanIPv4: merged["wan_ipaddr"]?.stringValue,
            authState: authState,
            battery: battery,
            rf: rf,
            traffic: traffic,
            stations: stations,
            sms: sms,
            updatedAt: Date(),
            rawDiagnosticJSON: diagnosticJSON
        )
    }

    private func firstInt(in map: [String: FlexibleJSONValue], keys: [String]) -> Int? {
        for key in keys {
            if let v = map[key]?.intValue { return v }
        }
        return nil
    }

    private func firstDouble(in map: [String: FlexibleJSONValue], keys: [String]) -> Double? {
        for key in keys {
            if let v = map[key]?.doubleValue { return v }
        }
        return nil
    }

    private func firstCleanBand(in map: [String: FlexibleJSONValue], keys: [String]) -> String? {
        for key in keys {
            if let v = cleanBand(map[key]?.stringValue) { return v }
        }
        return nil
    }

    private func firstNonZero(in map: [String: FlexibleJSONValue], keys: [String]) -> String? {
        for key in keys {
            if let v = cleanNonZero(map[key]?.stringValue) { return v }
        }
        return nil
    }

    private func normalizeSignalDBm(_ raw: Int?) -> Int? {
        guard let val = raw, val != -32768, val != 0, abs(val) < 500 else { return nil }
        return val > 0 ? -val : val
    }

    private func normalizeValidDouble(_ raw: Double?) -> Double? {
        guard let val = raw, val != -32768, abs(val) < 1000 else { return nil }
        return val
    }

    private func cleanBand(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, s != "0", s != "-1", s != "--" else { return nil }
        return s.uppercased()
    }

    private func formatNumericBand(_ raw: String?, prefix: String) -> String? {
        guard let s = cleanBand(raw) else { return nil }
        if s.hasPrefix("N") || s.hasPrefix("B") {
            return s
        }
        return "\(prefix)\(s)"
    }

    private func formatBandwidthKHz(_ khz: Double?) -> String? {
        guard let khz, khz > 0 else { return nil }
        let mhz = khz / 1000.0
        if mhz.rounded() == mhz {
            return "\(Int(mhz))MHz"
        }
        return String(format: "%.1fMHz", mhz)
    }

    private func cleanNonZero(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, s != "0", s != "-1", s != "-32768" else { return nil }
        return s
    }

    private func parseMonthlyLimitBytes(sizeRaw: String?, unitRaw: String?) -> Int64? {
        guard let sizeRaw, !sizeRaw.isEmpty else { return nil }
        // ZTE often encodes "100_1024" (value_unitInMB) or plain number + unit
        if sizeRaw.contains("_") {
            let parts = sizeRaw.split(separator: "_")
            if parts.count == 2, let amount = Double(parts[0]), let unitMB = Double(parts[1]) {
                return Int64(amount * unitMB * 1024 * 1024)
            }
        }
        if let amount = Double(sizeRaw) {
            let unitMultiplierMB = Double(unitRaw ?? "1024") ?? 1024.0
            return Int64(amount * unitMultiplierMB * 1024 * 1024)
        }
        return nil
    }

    private func formatDiagnosticJSON(_ merged: [String: FlexibleJSONValue]) -> String {
        let sensitiveKeys: Set<String> = ["LD", "RD", "sim_imsi", "sim_iccid", "imei"]
        var dict: [String: String] = [:]
        for (k, v) in merged {
            if sensitiveKeys.contains(k) {
                dict[k] = "<redacted>"
            } else if let s = v.stringValue {
                dict[k] = s
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
