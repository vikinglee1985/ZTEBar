import Foundation
import Testing
@testable import ZTEBar

@Suite("ZTEBar Core Protocol & Formatting Tests")
struct ZTEBarTests {
    @Test("Decode real U30 Air B33 mixed-type JSON payload")
    func flexibleJSONDecodesRealU30AirPayload() throws {
        let raw = """
        {"model_name":"U30 Air","loginfo":"no","Z5g_rsrp":-92,"sim_slot":"1","network_signalbar":5,"ppp_status":"ipv4_ipv6_connected","network_provider_fullname":"中国移动","network_type":"5G","mc_modem_main_state":"modem_init_complete","wifi_chip1_ssid1_ssid":"ZTE_SAMPLE","flux_realtime_tx_thrpt":12480,"flux_realtime_rx_thrpt":2560000,"cr_version":"U30AirV1.0.0B33","wa_inner_version":"U30AirV1.0.0B33","battery_charging":"0","battery_value":"70","battery_vol_percent":"70","lte_rssi":""}
        """
        let map = try JSONDecoder().decode([String: FlexibleJSONValue].self, from: Data(raw.utf8))

        #expect(map["model_name"]?.stringValue == "U30 Air")
        #expect(map["Z5g_rsrp"]?.intValue == -92)
        #expect(map["network_signalbar"]?.intValue == 5)
        #expect(map["battery_vol_percent"]?.intValue == 70)
        #expect(map["flux_realtime_rx_thrpt"]?.int64Value == 2_560_000)
        #expect(map["lte_rssi"]?.stringValue == nil)
    }

    @Test("ZTE uppercase SHA-256 login v2 and AD signature")
    func zteSHA256UppercaseAndADComputation() {
        let adminHash = CryptoHelpers.sha256Upper("admin")
        #expect(adminHash == "8C6976E5B5410415BDE908BD4DEE15DFB167A9C873FC4BB8A81F6F2AB448A918")

        let v2 = CryptoHelpers.loginPasswordSHA256V2(password: "admin", ld: "TESTLD")
        #expect(v2 == CryptoHelpers.sha256Upper(adminHash + "TESTLD"))
        #expect(v2.count == 64)
        #expect(v2 == v2.uppercased())

        let ad = CryptoHelpers.computeAD(
            waInnerVersion: "U30AirV1.0.0B33",
            crVersion: "U30AirV1.0.0B33",
            rd: "sampleRD"
        )
        #expect(ad.count == 64)
        #expect(ad == ad.uppercased())
    }

    @Test("Distinguish U30 Air (battery) vs F50 Pro (USB powered)")
    func deviceKindDetection() {
        let u30 = DeviceKind.detect(modelName: "U30 Air", firmware: "U30AirV1.0.0B33", hasBatteryField: true)
        #expect(u30 == .u30Air)
        #expect(u30.hasBattery == true)

        let f50Pro = DeviceKind.detect(modelName: "F50 Pro", firmware: "F50ProV1.0.0B28", hasBatteryField: false)
        #expect(f50Pro == .f50Pro)
        #expect(f50Pro.hasBattery == false)

        let f50ProByFirmware = DeviceKind.detect(modelName: nil, firmware: "ZTE_F50PRO_B28", hasBatteryField: false)
        #expect(f50ProByFirmware == .f50Pro)
    }

    @Test("SMS decoding (Base64 & UCS-2 hex), date formatting, and OTP extraction")
    func smsDecodingAndOTPExtraction() {
        let chinese = "【中国移动】您的验证码是：482910，5分钟内有效。"
        let b64 = Data(chinese.utf8).base64EncodedString()
        let decodedB64 = CryptoHelpers.decodeSMSContent(b64)
        #expect(decodedB64 == chinese)
        #expect(CryptoHelpers.extractVerificationCode(from: decodedB64) == "482910")

        let ucs2Hex = "0043006F00640065003A00200039003000330031"
        let decodedHex = CryptoHelpers.decodeSMSContent(ucs2Hex)
        #expect(decodedHex == "Code: 9031")
        #expect(CryptoHelpers.extractVerificationCode(from: decodedHex) == "9031")

        #expect(CryptoHelpers.formatZTESMSDate("26,12,16,17,05,12,+8") == "2026-12-16 17:05:12")
    }

    @Test("Decode real U30 Air network_information 5G RF payload")
    func decodeNetworkInformationRFPayload() throws {
        let raw = """
        {"Nr_bands":"28","Nr_band_widths":"30000","Nr_fcn":152650,"Nr_pci":123,"Nr_cell_id":12345678901,"Nr_signal_strength":-92,"Nr_snr":18,"nr_rsrp":-91,"nr_rsrq":-5,"network_type":20,"Lte_ca_status":""}
        """
        let map = try JSONDecoder().decode([String: FlexibleJSONValue].self, from: Data(raw.utf8))
        #expect(map["Nr_bands"]?.stringValue == "28")
        #expect(map["Nr_band_widths"]?.doubleValue == 30000)
        #expect(map["Nr_pci"]?.stringValue == "123")
        #expect(map["Nr_snr"]?.doubleValue == 18)
        #expect(map["nr_rsrp"]?.intValue == -91)
        #expect(map["nr_rsrq"]?.doubleValue == -5)
    }

    @Test("Speed, bytes, and uptime formatters")
    func byteAndSpeedFormatting() {
        #expect(ByteFormatters.formatSpeed(512) == "512 B/s")
        #expect(ByteFormatters.formatSpeed(1536) == "1.5 KB/s")
        #expect(ByteFormatters.formatSpeed(2 * 1024 * 1024) == "2.00 MB/s")
        #expect(ByteFormatters.formatCompactSpeed(1_572_864) == "1.5M")
        #expect(ByteFormatters.formatBytes(1024 * 1024 * 1024) == "1.00 GB")
        #expect(ByteFormatters.formatDuration(3661) == "1:01:01")
    }

    @Test("SMS sending encoder, encode_type detection, and timestamp formatting")
    func smsSendingEncodingAndTimestamp() {
        #expect(CryptoHelpers.encodeSMSMessage("101") == "003100300031")
        #expect(CryptoHelpers.smsEncodeType(for: "101") == "GSM7_default")
        #expect(CryptoHelpers.smsEncodeType(for: "CXLL") == "GSM7_default")

        let cnHex = CryptoHelpers.encodeSMSMessage("查询流量")
        #expect(cnHex == "67E58BE26D4191CF")
        #expect(CryptoHelpers.decodeSMSContent(cnHex) == "查询流量")
        #expect(CryptoHelpers.smsEncodeType(for: "查询流量") == "UNICODE")

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 17
        comps.hour = 0
        comps.minute = 52
        comps.second = 9
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = cal.date(from: comps)!
        #expect(CryptoHelpers.formatZTESendSMSTime(date, timeZone: tz) == "26;12;17;00;52;09;+8")
    }

    @Test("Mihomo proxies parsing, chain resolution, and flag badge extraction")
    func mihomoProxiesAndChainResolution() throws {
        let json = """
        {
          "proxies": {
            "GLOBAL": {
              "name": "GLOBAL",
              "type": "Selector",
              "now": "🚀 手动选择",
              "all": ["DIRECT", "🚀 手动选择", "🤖 ChatGPT", "🇯🇵 日本节点", "日本 01"]
            },
            "🚀 手动选择": {
              "name": "🚀 手动选择",
              "type": "Selector",
              "now": "🇯🇵 日本节点",
              "all": ["🇯🇵 日本节点", "🇭🇰 香港节点", "日本 01"]
            },
            "🤖 ChatGPT": {
              "name": "🤖 ChatGPT",
              "type": "Selector",
              "now": "🇺🇸 美国 01",
              "all": ["🇺🇸 美国 01", "🚀 手动选择"]
            },
            "🇯🇵 日本节点": {
              "name": "🇯🇵 日本节点",
              "type": "URLTest",
              "now": "日本 01",
              "all": ["日本 01"]
            },
            "日本 01": {
              "name": "日本 01",
              "type": "AnyTLS",
              "history": [{"delay": 48}]
            },
            "🇺🇸 美国 01": {
              "name": "🇺🇸 美国 01",
              "type": "AnyTLS",
              "history": [{"delay": 182}]
            }
          }
        }
        """

        let parsed = try #require(MihomoAPIClient.parseProxiesResponse(Data(json.utf8)))
        #expect(parsed.orderedGroupNames == ["🚀 手动选择", "🤖 ChatGPT", "🇯🇵 日本节点", "GLOBAL"])

        let snap = MihomoSnapshot(
            host: "192.168.0.1",
            port: 9090,
            version: "v1.19.10",
            mode: .rule,
            proxiesByName: parsed.proxiesByName,
            orderedGroupNames: parsed.orderedGroupNames,
            providers: [],
            updatedAt: Date()
        )

        #expect(snap.primaryGroupName == "🚀 手动选择")
        #expect(snap.primaryExitChain == ["🚀 手动选择", "🇯🇵 日本节点", "日本 01"])
        #expect(snap.resolvedExitNode(for: "🚀 手动选择")?.latestDelay == 48)
        #expect(snap.primaryMenuBarBadge == "🇯🇵")
        #expect(MihomoFlagHelper.extractRegionFlag(from: "香港 IPLC 01") == "🇭🇰")
        #expect(MihomoFlagHelper.extractRegionFlag(from: "🇺🇸 美国 01") == "🇺🇸")
    }

    @Test("Mihomo providers parsing and subscription info calculation")
    func mihomoProvidersParsing() throws {
        let json = """
        {
          "providers": {
            "default": {
              "name": "default",
              "vehicleType": "Compatible",
              "proxies": []
            },
            "provider1": {
              "name": "provider1",
              "vehicleType": "HTTP",
              "updatedAt": "2026-12-17T10:00:00Z",
              "proxies": [{"name": "HK-01", "type": "AnyTLS"}, {"name": "JP-01", "type": "AnyTLS"}],
              "subscriptionInfo": {
                "Upload": 1073741824,
                "Download": 2147483648,
                "Total": 10737418240,
                "Expire": 1800000000
              }
            }
          }
        }
        """

        let providers = try #require(MihomoAPIClient.parseProvidersResponse(Data(json.utf8)))
        #expect(providers.count == 1)
        let p = try #require(providers.first)
        #expect(p.name == "provider1")
        #expect(p.nodeCount == 2)
        #expect(p.isUpdatable == true)

        let sub = try #require(p.subscriptionInfo)
        #expect(sub.usedBytes == 3_221_225_472)
        #expect(sub.total == 10_737_418_240)
        #expect(sub.usageRatio > 0.29 && sub.usageRatio < 0.31)
        #expect(sub.expireDateText != nil)
    }

    @Test("Mihomo path segment encoding handles emoji, spaces, and slashes safely")
    func mihomoPathEncoding() {
        let encoded = MihomoAPIClient.encodePathSegment("🚀 手动选择/A")
        #expect(!encoded.contains(" "))
        #expect(!encoded.contains("/"))
        #expect(encoded.contains("%2F"))
    }

    @Test("SIM switch capability detection for F50 Pro (2 built-in + 2 physical) and U30 Air (2 built-in)")
    func simSwitchCapabilities() throws {
        // Real F50 Pro B28 capability payload with live SIM1 carrier + remembered SIM2 carrier
        let f50Sim = try #require(SIMSwitchInfo.build(
            dualSimSupport: "1",
            simSlot: "11",
            smartSwitch: "1",
            supportPSim: "1",
            supportESimCM: "0",
            supportESimCT: "1",
            supportESimCU: "1",
            deviceKind: .f50Pro,
            currentCarrier: "中国电信",
            rememberedCarriers: ["12": "中国移动"]
        ))
        #expect(f50Sim.builtInOptions.map(\.id) == ["1", "2"])
        #expect(f50Sim.builtInOptions.map(\.shortTitle) == ["中国电信", "中国联通"])
        #expect(f50Sim.physicalOptions.map(\.id) == ["11", "12"])
        #expect(f50Sim.physicalOptions.map(\.shortTitle) == ["SIM1 · 电信", "SIM2 · 移动"])
        #expect(f50Sim.currentOption?.title == "卡槽 SIM1 · 中国电信")
        #expect(f50Sim.isCurrentPhysical == true)
        #expect(f50Sim.smartSwitchEnabled == true)

        // Real U30 Air B33 capability payload (firmware returns "0" for unsupported is_support_* flags, dual_sim_support=1)
        let u30Sim = try #require(SIMSwitchInfo.build(
            dualSimSupport: "1",
            simSlot: "1",
            smartSwitch: "0",
            supportPSim: "0",
            supportESimCM: "0",
            supportESimCT: "0",
            supportESimCU: "0",
            deviceKind: .u30Air,
            currentCarrier: "中国移动"
        ))
        #expect(u30Sim.builtInOptions.map(\.id) == ["0", "1"])
        #expect(u30Sim.builtInOptions.map(\.shortTitle) == ["中国电信", "中国移动"])
        #expect(u30Sim.physicalOptions.isEmpty)
        #expect(u30Sim.currentOption?.title == "内置中国移动")
        #expect(u30Sim.isCurrentPhysical == false)
    }

    @Test("5-bar signal icon renderer clamps and distinguishes 4/5 vs 5/5")
    func fiveBarSignalIconRenderer() {
        #expect(SignalIconRenderer.clampedBars(-2) == 0)
        #expect(SignalIconRenderer.clampedBars(4) == 4)
        #expect(SignalIconRenderer.clampedBars(5) == 5)
        #expect(SignalIconRenderer.clampedBars(9) == 5)

        let img4 = SignalIconRenderer.menuBarImage(bars: 4)
        let img5 = SignalIconRenderer.menuBarImage(bars: 5)
        #expect(img4.isTemplate == true)
        #expect(img5.isTemplate == true)
        #expect(img4.accessibilityDescription == "Signal 4 of 5")
        #expect(img5.accessibilityDescription == "Signal 5 of 5")
    }

    @Test("Local AES-256-GCM credential vault encrypts on disk and round-trips cleanly")
    func localEncryptedCredentialVault() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZTEBarVaultTest-\(UUID().uuidString)", isDirectory: true)
        let vaultFile = tempDir.appendingPathComponent("credentials.enc")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let writer = KeychainStore(storageURL: vaultFile)
        #expect(writer.savePassword("SuperSecretAdmin123", for: "F50 Pro-TEST") == true)
        #expect(writer.saveMihomoSecret("MihomoToken999", for: "F50 Pro-TEST") == true)

        // Ensure raw ciphertext on disk does not contain plaintext passwords
        let rawOnDisk = try Data(contentsOf: vaultFile)
        let rawString = String(decoding: rawOnDisk, as: UTF8.self)
        #expect(!rawString.contains("SuperSecretAdmin123"))
        #expect(!rawString.contains("MihomoToken999"))

        // Cold-load from a brand-new instance and verify decryption
        let reader = KeychainStore(storageURL: vaultFile)
        #expect(reader.password(for: "F50 Pro-TEST") == "SuperSecretAdmin123")
        #expect(reader.mihomoSecret(for: "F50 Pro-TEST") == "MihomoToken999")
        #expect(reader.allSavedAccounts() == ["F50 Pro-TEST"])
        #expect(reader.allSavedMihomoAccounts() == ["F50 Pro-TEST"])

        #expect(reader.deletePassword(for: "F50 Pro-TEST") == true)
        #expect(reader.password(for: "F50 Pro-TEST") == nil)
        #expect(reader.mihomoSecret(for: "F50 Pro-TEST") == "MihomoToken999")
    }

    @Test("Router password persistence only saves permanently when both save and auto-login are enabled")
    func routerPasswordPersistencePolicy() {
        let offOff = RouterPasswordPersistenceMode.resolve(savePassword: false, autoLogin: false)
        #expect(offOff == .sessionOnly)
        #expect(offOff.shouldPersistToDisk == false)
        #expect(offOff.shouldAutoLogin == false)

        let offOn = RouterPasswordPersistenceMode.resolve(savePassword: false, autoLogin: true)
        #expect(offOn == .sessionOnly)
        #expect(offOn.shouldPersistToDisk == false)
        #expect(offOn.shouldAutoLogin == false)

        let onOff = RouterPasswordPersistenceMode.resolve(savePassword: true, autoLogin: false)
        #expect(onOff == .memoryOnly)
        #expect(onOff.shouldPersistToDisk == false)
        #expect(onOff.shouldAutoLogin == false)

        let onOn = RouterPasswordPersistenceMode.resolve(savePassword: true, autoLogin: true)
        #expect(onOn == .permanentAutoLogin)
        #expect(onOn.shouldPersistToDisk == true)
        #expect(onOn.shouldAutoLogin == true)
    }
}
