import CryptoKit
import Foundation

public enum CryptoHelpers {
    /// ZTE WebUI SHA256 uses UPPERCASE hex digits (`p = 1` -> "0123456789ABCDEF").
    public static func sha256Upper(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    public static func base64Encode(_ input: String) -> String {
        Data(input.utf8).base64EncodedString()
    }

    /// ZTE `WEB_ATTR_IF_SUPPORT_SHA256 == 2` login password hash:
    /// `SHA256(SHA256(password) + LD)`
    public static func loginPasswordSHA256V2(password: String, ld: String) -> String {
        sha256Upper(sha256Upper(password) + ld)
    }

    /// ZTE `WEB_ATTR_IF_SUPPORT_SHA256 == 1` login password hash:
    /// `SHA256(Base64(password))`
    public static func loginPasswordSHA256V1(password: String) -> String {
        sha256Upper(base64Encode(password))
    }

    /// ZTE `ACCESSIBLE_ID_SUPPORT` POST request signature:
    /// `AD = SHA256(SHA256(wa_inner_version + cr_version) + RD)`
    public static func computeAD(waInnerVersion: String, crVersion: String, rd: String) -> String {
        let first = sha256Upper(waInnerVersion + crVersion)
        return sha256Upper(first + rd)
    }

    /// Decodes ZTE SMS body which may be UTF-16BE hex (UCS-2), Base64 UTF-8, or plain text.
    public static func decodeSMSContent(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 1. Check UCS-2 / UTF-16BE hex string (length multiple of 4, hex only)
        if trimmed.count >= 4,
           trimmed.count % 4 == 0,
           trimmed.allSatisfy({ $0.isHexDigit }) {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(trimmed.count / 2)
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex {
                let nextIdx = trimmed.index(idx, offsetBy: 2)
                if let byte = UInt8(trimmed[idx..<nextIdx], radix: 16) {
                    bytes.append(byte)
                }
                idx = nextIdx
            }
            if let decoded = String(bytes: bytes, encoding: .utf16BigEndian),
               !decoded.isEmpty,
               decoded.unicodeScalars.allSatisfy({ $0.value >= 0x09 }) {
                return decoded
            }
        }

        // 2. Check Base64 UTF-8 (used by newer ZTE B28/B33 service.js: `Base64.decode(msg.content)`)
        if let data = Data(base64Encoded: trimmed, options: [.ignoreUnknownCharacters]),
           !data.isEmpty,
           let utf8 = String(data: data, encoding: .utf8),
           !utf8.isEmpty {
            return utf8
        }

        return trimmed
    }

    /// Formats ZTE SMS date strings like `"26,12,16,17,05,12,+8"` -> `"2026-12-16 17:05:12"`.
    public static func formatZTESMSDate(_ raw: String) -> String {
        let parts = raw.split(separator: ",").map(String.init)
        guard parts.count >= 6 else { return raw }
        let year = parts[0].count == 2 ? "20\(parts[0])" : parts[0]
        return "\(year)-\(parts[1])-\(parts[2]) \(parts[3]):\(parts[4]):\(parts[5])"
    }

    /// Formats `Date` for ZTE `SEND_SMS` `sms_time` parameter: `"YY;MM;DD;HH;MM;SS;+8"`.
    public static func formatZTESendSMSTime(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let yy = (comps.year ?? 2026) % 100
        let mm = comps.month ?? 1
        let dd = comps.day ?? 1
        let hh = comps.hour ?? 0
        let min = comps.minute ?? 0
        let ss = comps.second ?? 0
        let tzHours = timeZone.secondsFromGMT(for: date) / 3600
        let tzStr = tzHours >= 0 ? "+\(tzHours)" : "\(tzHours)"
        return String(format: "%02d;%02d;%02d;%02d;%02d;%02d;%@", yy, mm, dd, hh, min, ss, tzStr)
    }

    /// Encodes SMS text into ZTE `SEND_SMS` `MessageBody` hex format (matching ZTE `util.js` `encodeMessage`).
    /// Each UTF-16 BMP code unit becomes 4 uppercase hex chars; astral scalars encode as full Unicode scalar hex.
    public static func encodeSMSMessage(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var result = ""
        result.reserveCapacity(text.utf16.count * 4)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value > 0xFFFF {
                result += String(format: "%X", value)
            } else {
                result += String(format: "%04X", value)
            }
        }
        return result
    }

    /// Returns ZTE `SEND_SMS` `encode_type` (`"GSM7_default"` for basic GSM7 ASCII, `"UNICODE"` otherwise).
    public static func smsEncodeType(for text: String) -> String {
        // Basic single-byte GSM 03.38 safe subset (digits, letters, spaces, standard punctuation).
        let gsm7Basic = Set("@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà")
        for ch in text {
            if !gsm7Basic.contains(ch) {
                return "UNICODE"
            }
        }
        return "GSM7_default"
    }

    /// Extracts a likely 4-8 digit OTP / verification code from Chinese or English SMS text.
    public static func extractVerificationCode(from text: String) -> String? {
        let keywords = ["验证码", "校验码", "动态码", "确认码", "安全码", "口令", "code", "otp", "passcode", "pin"]
        let lower = text.lowercased()
        guard keywords.contains(where: { lower.contains($0) }) else {
            return nil
        }

        // Prefer digits right after a keyword (e.g. "验证码：123456" or "code is 482910")
        let targetedPatterns = [
            #"(?:验证码|校验码|动态码|确认码|安全码|口令|code|otp|passcode)[^\d]{0,10}(\d{4,8})\b"#,
            #"\b(\d{4,8})\b[^\d]{0,10}(?:为您的|是您的|验证码|校验码|动态码|is your)"#
        ]
        for pattern in targetedPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text) {
                return String(text[range])
            }
        }

        // Fallback: first standalone 4-6 digit token
        if let regex = try? NSRegularExpression(pattern: #"(?<!\d)(\d{4,6})(?!\d)"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text) {
            return String(text[range])
        }
        return nil
    }
}
