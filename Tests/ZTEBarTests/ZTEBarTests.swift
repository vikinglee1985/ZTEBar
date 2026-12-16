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
}
