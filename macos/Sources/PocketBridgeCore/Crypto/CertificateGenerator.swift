import Crypto
import Foundation
import SwiftASN1
import X509

public enum CertificateGenerator {
    /// Generates a new ECDSA P-256 identity with a self-signed X.509 v3 certificate per Protocol v1 §2.2.
    public static func generate(deviceId: UUID = UUID(), now: Date = Date()) throws -> DeviceIdentity {
        let privateKey = P256.Signing.PrivateKey()
        let certPrivateKey = Certificate.PrivateKey(privateKey)
        let idString = deviceId.uuidString.lowercased()

        // Positive random 128-bit serial number (MSB cleared, guaranteed non-zero).
        var serialBytes = RandomBytes.generate(count: 16)
        serialBytes[0] &= 0x7F
        if serialBytes.allSatisfy({ $0 == 0 }) {
            serialBytes[15] = 1
        }
        let serial = Certificate.SerialNumber(bytes: serialBytes)

        let name = try DistinguishedName {
            CommonName("PocketBridge-\(idString)")
        }

        let notBefore = now.addingTimeInterval(-300)
        let notAfter = Calendar(identifier: .gregorian).date(byAdding: .year, value: 5, to: now)
            ?? now.addingTimeInterval(5 * 365 * 24 * 3600)

        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.notCertificateAuthority)
            Critical(KeyUsage(digitalSignature: true))
            try ExtendedKeyUsage([.serverAuth, .clientAuth])
            SubjectAlternativeNames([
                .uniformResourceIdentifier("urn:pocketbridge:device:\(idString)"),
            ])
        }

        let certificate = try Certificate(
            version: .v3,
            serialNumber: serial,
            publicKey: certPrivateKey.publicKey,
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: certPrivateKey
        )

        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return DeviceIdentity(
            deviceId: deviceId,
            privateKeyPEM: privateKey.pemRepresentation,
            certificateDER: serializer.serializedBytes
        )
    }
}
