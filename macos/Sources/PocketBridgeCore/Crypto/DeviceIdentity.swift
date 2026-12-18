import Crypto
import Foundation
import NIOSSL
import X509

public struct DeviceIdentity: Sendable, Codable, Equatable {
    public let deviceId: UUID
    public let privateKeyPEM: String
    public let certificateDER: [UInt8]
    public let fingerprint: String

    public init(deviceId: UUID, privateKeyPEM: String, certificateDER: [UInt8]) {
        self.deviceId = deviceId
        self.privateKeyPEM = privateKeyPEM
        self.certificateDER = certificateDER
        self.fingerprint = Fingerprint.compute(derBytes: certificateDER)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let deviceId = try container.decode(UUID.self, forKey: .deviceId)
        let privateKeyPEM = try container.decode(String.self, forKey: .privateKeyPEM)
        let certBase64 = try container.decode(String.self, forKey: .certDER)
        guard let certData = Data(base64Encoded: certBase64) else {
            throw DecodingError.dataCorruptedError(
                forKey: .certDER,
                in: container,
                debugDescription: "Invalid base64 certificate DER"
            )
        }
        self.init(deviceId: deviceId, privateKeyPEM: privateKeyPEM, certificateDER: Array(certData))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(privateKeyPEM, forKey: .privateKeyPEM)
        try container.encode(Data(certificateDER).base64EncodedString(), forKey: .certDER)
    }

    private enum CodingKeys: String, CodingKey {
        case deviceId
        case privateKeyPEM
        case certDER
    }

    public var deviceIdString: String {
        deviceId.uuidString.lowercased()
    }

    public func nioCertificate() throws -> NIOSSLCertificate {
        try NIOSSLCertificate(bytes: certificateDER, format: .der)
    }

    public func nioPrivateKey() throws -> NIOSSLPrivateKey {
        try NIOSSLPrivateKey(bytes: Array(privateKeyPEM.utf8), format: .pem)
    }

    public func x509Certificate() throws -> Certificate {
        try Certificate(derEncoded: certificateDER)
    }

    public func signingPrivateKey() throws -> P256.Signing.PrivateKey {
        try P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)
    }
}
