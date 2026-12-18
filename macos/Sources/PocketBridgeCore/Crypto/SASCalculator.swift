import Crypto
import Foundation

public enum SASCalculator {
    public enum Error: Swift.Error, Sendable, Equatable {
        case invalidFingerprint(String)
    }

    /// Computes the 6-digit Short Authentication String per Protocol v1 §4.2.
    public static func compute(
        hostFingerprint: String,
        clientFingerprint: String,
        pairingToken: String
    ) throws -> String {
        guard let hostHex = Fingerprint.hexPart(hostFingerprint) else {
            throw Error.invalidFingerprint(hostFingerprint)
        }
        guard let clientHex = Fingerprint.hexPart(clientFingerprint) else {
            throw Error.invalidFingerprint(clientFingerprint)
        }
        let preimage = "pocketbridge-sas-v1|\(hostHex)|\(clientHex)|\(pairingToken)"
        let digest = Array(SHA256.hash(data: Data(preimage.utf8)))
        let value = (
            (UInt32(digest[0]) << 24)
            | (UInt32(digest[1]) << 16)
            | (UInt32(digest[2]) << 8)
            | UInt32(digest[3])
        ) & 0x7FFF_FFFF
        let raw = String(value % 1_000_000)
        if raw.count >= 6 { return raw }
        return String(repeating: "0", count: 6 - raw.count) + raw
    }

    /// Formats a 6-digit SAS as `XXX-XXX` for UI display.
    public static func format(_ sas: String) -> String {
        guard sas.count == 6 else { return sas }
        let idx = sas.index(sas.startIndex, offsetBy: 3)
        return "\(sas[..<idx])-\(sas[idx...])"
    }
}
