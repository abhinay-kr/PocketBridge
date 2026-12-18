import Crypto
import Foundation
import Testing
@testable import PocketBridgeCore

private struct TestVectors: Codable {
    struct SASVector: Codable {
        let hostFingerprint: String
        let clientFingerprint: String
        let pairingToken: String
        let expectedDigestHex: String
        let expectedSas: String
        let expectedFormattedSas: String
    }

    struct SanitizerVector: Codable {
        let fileId: String
        let input: String
        let expected: String
    }

    let sasVectors: [SASVector]
    let filenameSanitizationVectors: [SanitizerVector]
    let emptyFileSha256: String
}

private func loadTestVectors() throws -> TestVectors {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PocketBridgeCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // macos
        .deletingLastPathComponent() // repo root
        .appendingPathComponent("docs/test-vectors.json")
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(TestVectors.self, from: data)
}

@Test func sasConformanceVectors() throws {
    let vectors = try loadTestVectors()
    #expect(!vectors.sasVectors.isEmpty)
    for v in vectors.sasVectors {
        let sas = try SASCalculator.compute(
            hostFingerprint: v.hostFingerprint,
            clientFingerprint: v.clientFingerprint,
            pairingToken: v.pairingToken
        )
        #expect(sas == v.expectedSas)
        #expect(SASCalculator.format(sas) == v.expectedFormattedSas)
    }
}

@Test func filenameSanitizationVectors() throws {
    let vectors = try loadTestVectors()
    #expect(vectors.filenameSanitizationVectors.count == 9)
    for v in vectors.filenameSanitizationVectors {
        let actual = FilenameSanitizer.sanitize(v.input, fileId: v.fileId)
        #expect(actual == v.expected, "Input \(v.input.debugDescription) expected \(v.expected) got \(actual)")
    }
}

@Test func filenameTruncationPreservesExtension() {
    let longStem = String(repeating: "a", count: 250)
    let sanitized = FilenameSanitizer.sanitize("\(longStem).pdf", fileId: "f1")
    #expect(sanitized.utf8.count <= 200)
    #expect(sanitized.hasSuffix(".pdf"))
}

@Test func filenameTruncationHandlesMultibyteUTF8() {
    let longStem = String(repeating: "é", count: 150) // 2 bytes each = 300 bytes
    let sanitized = FilenameSanitizer.sanitize("\(longStem).txt", fileId: "f1")
    #expect(sanitized.utf8.count <= 200)
    #expect(sanitized.hasSuffix(".txt"))
}

@Test func collisionResolverAppendsNumericSuffix() {
    let existing: Set<String> = ["a.txt", "a (1).txt"]
    #expect(CollisionResolver.uniqueName(for: "b.txt", existing: existing) == "b.txt")
    #expect(CollisionResolver.uniqueName(for: "a.txt", existing: existing) == "a (2).txt")
    #expect(CollisionResolver.uniqueName(for: "README", existing: ["README"]) == "README (1)")
}

@Test func emptyFileSha256Vector() throws {
    let vectors = try loadTestVectors()
    let digest = SHA256.hash(data: Data())
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    #expect(hex == vectors.emptyFileSha256)
}

@Test func qrPayloadRoundTripUsesBase64URL() throws {
    let fp = "sha256:" + String(repeating: "ab", count: 32)
    let payload = QRPairingPayload(
        id: "550e8400-e29b-41d4-a716-446655440000",
        n: "Test Mac",
        p: .macos,
        addrs: ["192.168.1.42"],
        port: 54433,
        fp: fp,
        tok: RandomBytes.pairingToken(),
        exp: 1_797_635_180
    )
    let uri = try payload.pairingURI()
    #expect(uri.hasPrefix("pocketbridge://pair/v1?d="))
    let dParam = String(uri.dropFirst("pocketbridge://pair/v1?d=".count))
    #expect(!dParam.contains("+"))
    #expect(!dParam.contains("/"))
    #expect(!dParam.contains("="))

    let parsed = try QRPairingPayload(uri: uri)
    #expect(parsed == payload)
}
