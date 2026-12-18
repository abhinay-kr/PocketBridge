import Foundation

public enum PocketBridgeConstants {
    public static let protocolVersion = 1
    public static let minSupportedVersion = 1
    public static let appVersion = "0.1.0"
    public static let serviceType = "_pocketbridge._tcp"
    public static let defaultMaxFileSizeBytes: Int64 = 10_737_418_240
    public static let defaultMaxFilesPerTransfer = 500
    public static let pairingTTLSeconds: TimeInterval = 180
    public static let maxFailedPairingAttempts = 5
}

public enum DevicePlatform: String, Codable, Sendable, Equatable {
    case macos
    case android
}

public enum RFC3339 {
    public static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func parse(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}

public struct HealthResponse: Codable, Sendable, Equatable {
    public let status: String
    public let protocolVersion: Int
    public let minSupportedVersion: Int

    public init(
        status: String = "ok",
        protocolVersion: Int = PocketBridgeConstants.protocolVersion,
        minSupportedVersion: Int = PocketBridgeConstants.minSupportedVersion
    ) {
        self.status = status
        self.protocolVersion = protocolVersion
        self.minSupportedVersion = minSupportedVersion
    }
}

public struct DeviceCapabilities: Codable, Sendable, Equatable {
    public let maxFileSizeBytes: Int64
    public let maxFilesPerTransfer: Int
    public let supportsOffsetResume: Bool

    public init(
        maxFileSizeBytes: Int64 = PocketBridgeConstants.defaultMaxFileSizeBytes,
        maxFilesPerTransfer: Int = PocketBridgeConstants.defaultMaxFilesPerTransfer,
        supportsOffsetResume: Bool = false
    ) {
        self.maxFileSizeBytes = maxFileSizeBytes
        self.maxFilesPerTransfer = maxFilesPerTransfer
        self.supportsOffsetResume = supportsOffsetResume
    }
}

public struct DeviceInfoResponse: Codable, Sendable, Equatable {
    public let deviceId: String
    public let name: String
    public let platform: DevicePlatform
    public let appVersion: String
    public let protocolVersion: Int
    public let capabilities: DeviceCapabilities

    public init(
        deviceId: String,
        name: String,
        platform: DevicePlatform,
        appVersion: String = PocketBridgeConstants.appVersion,
        protocolVersion: Int = PocketBridgeConstants.protocolVersion,
        capabilities: DeviceCapabilities = DeviceCapabilities()
    ) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.appVersion = appVersion
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
    }
}

public struct PairRequest: Codable, Sendable, Equatable {
    public let pairingToken: String
    public let deviceId: String
    public let name: String
    public let platform: DevicePlatform
    public let certFingerprint: String
    public let listenPort: Int

    public init(
        pairingToken: String,
        deviceId: String,
        name: String,
        platform: DevicePlatform,
        certFingerprint: String,
        listenPort: Int = 0
    ) {
        self.pairingToken = pairingToken
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.certFingerprint = certFingerprint
        self.listenPort = listenPort
    }
}

public enum PairingStatus: String, Codable, Sendable, Equatable {
    case pendingApproval = "pending_approval"
    case approved
    case rejected
    case expired
    case cancelled
}

public struct PairResponse: Codable, Sendable, Equatable {
    public let requestId: String
    public let status: PairingStatus
    public let sas: String
    public let expiresAt: String

    public init(requestId: String, status: PairingStatus, sas: String, expiresAt: String) {
        self.requestId = requestId
        self.status = status
        self.sas = sas
        self.expiresAt = expiresAt
    }
}

public struct PairedDeviceDTO: Codable, Sendable, Equatable {
    public let deviceId: String
    public let name: String
    public let platform: DevicePlatform
    public let certFingerprint: String

    public init(deviceId: String, name: String, platform: DevicePlatform, certFingerprint: String) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.certFingerprint = certFingerprint
    }
}

public struct PairStatusResponse: Codable, Sendable, Equatable {
    public let requestId: String
    public let status: PairingStatus
    public let device: PairedDeviceDTO?

    public init(requestId: String, status: PairingStatus, device: PairedDeviceDTO? = nil) {
        self.requestId = requestId
        self.status = status
        self.device = device
    }
}

public struct QRPairingPayload: Codable, Sendable, Equatable {
    public enum ParseError: Error, Sendable, Equatable {
        case invalidScheme
        case missingDataParameter
        case invalidBase64
        case invalidJSON
        case unsupportedVersion(Int)
        case invalidFingerprint
        case invalidPort
        case emptyAddresses
    }

    public let v: Int
    public let id: String
    public let n: String
    public let p: DevicePlatform
    public let addrs: [String]
    public let port: Int
    public let fp: String
    public let tok: String
    public let exp: Int64

    public init(
        v: Int = PocketBridgeConstants.protocolVersion,
        id: String,
        n: String,
        p: DevicePlatform,
        addrs: [String],
        port: Int,
        fp: String,
        tok: String,
        exp: Int64
    ) {
        self.v = v
        self.id = id
        self.n = n
        self.p = p
        self.addrs = addrs
        self.port = port
        self.fp = fp
        self.tok = tok
        self.exp = exp
    }

    public func pairingURI() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let jsonData = try encoder.encode(self)
        let encoded = Base64URL.encode(jsonData)
        return "pocketbridge://pair/v1?d=\(encoded)"
    }

    public init(uri: String) throws {
        guard let components = URLComponents(string: uri),
              components.scheme?.lowercased() == "pocketbridge",
              components.host?.lowercased() == "pair",
              components.path == "/v1"
        else {
            throw ParseError.invalidScheme
        }
        guard let dataParam = components.queryItems?.first(where: { $0.name == "d" })?.value,
              !dataParam.isEmpty
        else {
            throw ParseError.missingDataParameter
        }
        guard let rawJSON = Base64URL.decode(dataParam) else {
            throw ParseError.invalidBase64
        }
        let decoded: QRPairingPayload
        do {
            decoded = try JSONDecoder().decode(QRPairingPayload.self, from: rawJSON)
        } catch {
            throw ParseError.invalidJSON
        }
        guard decoded.v == PocketBridgeConstants.protocolVersion else {
            throw ParseError.unsupportedVersion(decoded.v)
        }
        guard Fingerprint.isValid(decoded.fp) else {
            throw ParseError.invalidFingerprint
        }
        guard decoded.port > 0 && decoded.port <= 65535 else {
            throw ParseError.invalidPort
        }
        guard !decoded.addrs.isEmpty else {
            throw ParseError.emptyAddresses
        }
        self = decoded
    }
}
