import Crypto
import Foundation

public enum Fingerprint {
    public static let prefix = "sha256:"

    public static func compute(derBytes: [UInt8]) -> String {
        let digest = SHA256.hash(data: derBytes)
        return prefix + digest.map { hexByte($0) }.joined()
    }

    public static func isValid(_ fingerprint: String) -> Bool {
        hexPart(fingerprint) != nil
    }

    /// Returns the 64-character lowercase hex digest if `fingerprint` matches `^sha256:[0-9a-f]{64}$`.
    public static func hexPart(_ fingerprint: String) -> String? {
        guard fingerprint.hasPrefix(prefix) else { return nil }
        let hex = fingerprint.dropFirst(prefix.count)
        guard hex.count == 64 else { return nil }
        for scalar in hex.unicodeScalars {
            let v = scalar.value
            let isDigit = v >= 0x30 && v <= 0x39
            let isLowerHex = v >= 0x61 && v <= 0x66
            if !isDigit && !isLowerHex { return nil }
        }
        return String(hex)
    }

    /// First `length` hex chars (for non-authoritative mDNS TXT `fp` hint).
    public static func shortHint(_ fingerprint: String, length: Int = 16) -> String? {
        guard let hex = hexPart(fingerprint) else { return nil }
        return String(hex.prefix(length))
    }

    private static let hexDigits: [Character] = Array("0123456789abcdef")

    private static func hexByte(_ byte: UInt8) -> String {
        String([hexDigits[Int(byte >> 4)], hexDigits[Int(byte & 0x0F)]])
    }
}

public enum ConstantTime {
    public static func equals(_ lhs: String, _ rhs: String) -> Bool {
        equals(Array(lhs.utf8), Array(rhs.utf8))
    }

    public static func equals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        var diff: UInt8 = lhs.count == rhs.count ? 0 : 1
        let maxCount = max(lhs.count, rhs.count)
        for i in 0..<maxCount {
            let a = i < lhs.count ? lhs[i] : 0
            let b = i < rhs.count ? rhs[i] : 0
            diff |= (a ^ b)
        }
        return diff == 0
    }
}

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func encode(_ bytes: [UInt8]) -> String {
        encode(Data(bytes))
    }

    public static func decode(_ string: String) -> Data? {
        guard !string.isEmpty else { return nil }
        // Reject padding or non-base64url chars
        for scalar in string.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A)   // a-z
                || (v >= 0x30 && v <= 0x39)   // 0-9
                || v == 0x2D                  // -
                || v == 0x5F                  // _
            if !ok { return nil }
        }
        let remainder = string.count % 4
        if remainder == 1 { return nil }
        var standard = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: standard)
    }
}

public enum RandomBytes {
    public static func generate(count: Int) -> [UInt8] {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255, using: &rng)
        }
        return bytes
    }

    public static func pairingToken() -> String {
        Base64URL.encode(generate(count: 32))
    }
}
