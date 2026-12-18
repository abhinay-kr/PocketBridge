import Foundation
import Testing
import X509
@testable import PocketBridgeCore

@Test func generatedCertificateMatchesProtocolProfile() throws {
    let now = Date()
    let deviceId = UUID()
    let identity = try CertificateGenerator.generate(deviceId: deviceId, now: now)

    #expect(Fingerprint.isValid(identity.fingerprint))

    let cert = try identity.x509Certificate()
    #expect(cert.version == .v3)
    #expect(cert.subject == cert.issuer)

    let bc = try cert.extensions.basicConstraints
    #expect(bc == .notCertificateAuthority)

    let ku = try cert.extensions.keyUsage
    #expect(ku?.digitalSignature == true)

    let eku = try cert.extensions.extendedKeyUsage
    #expect(eku?.contains(.serverAuth) == true)
    #expect(eku?.contains(.clientAuth) == true)

    let san = try cert.extensions.subjectAlternativeNames
    let expectedURI = "urn:pocketbridge:device:\(deviceId.uuidString.lowercased())"
    #expect(san?.contains(.uniformResourceIdentifier(expectedURI)) == true)

    let lifespanDays = cert.notValidAfter.timeIntervalSince(cert.notValidBefore) / 86_400
    #expect(lifespanDays > 1824 && lifespanDays < 1828) // ~5 years + 300s skew
}

@Test func fileIdentityStoreRoundTripAndPermissions() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pb-id-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = FileIdentityStore(directory: tempDir)
    #expect(try await store.load() == nil)

    let created = try await store.loadOrCreate()
    let loaded = try await store.loadOrCreate()
    #expect(created == loaded)

    let attrs = try FileManager.default.attributesOfItem(atPath: await store.fileURL.path)
    let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
    #expect(perms == 0o600)
}
