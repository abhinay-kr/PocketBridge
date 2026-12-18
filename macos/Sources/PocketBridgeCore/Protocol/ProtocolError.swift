import Foundation
import HTTPTypes

public enum ProtocolErrorCode: String, Codable, Sendable, CaseIterable {
    case badRequest = "PB_BAD_REQUEST"
    case fingerprintMismatch = "PB_FINGERPRINT_MISMATCH"
    case untrustedDevice = "PB_UNTRUSTED_DEVICE"
    case invalidPairingToken = "PB_INVALID_PAIRING_TOKEN"
    case invalidTransferToken = "PB_INVALID_TRANSFER_TOKEN"
    case pairingNotActive = "PB_PAIRING_NOT_ACTIVE"
    case receivingPaused = "PB_RECEIVING_PAUSED"
    case notFound = "PB_NOT_FOUND"
    case pairingAlreadyClaimed = "PB_PAIRING_ALREADY_CLAIMED"
    case transferNotApproved = "PB_TRANSFER_NOT_APPROVED"
    case transferCancelled = "PB_TRANSFER_CANCELLED"
    case offsetMismatch = "PB_OFFSET_MISMATCH"
    case limitExceeded = "PB_LIMIT_EXCEEDED"
    case sizeMismatch = "PB_SIZE_MISMATCH"
    case checksumMismatch = "PB_CHECKSUM_MISMATCH"
    case rateLimited = "PB_RATE_LIMITED"
    case insufficientStorage = "PB_INSUFFICIENT_STORAGE"
    case internalError = "PB_INTERNAL_ERROR"

    public var httpStatusCode: Int {
        switch self {
        case .badRequest, .fingerprintMismatch: 400
        case .untrustedDevice, .invalidPairingToken, .invalidTransferToken: 401
        case .pairingNotActive, .receivingPaused: 403
        case .notFound: 404
        case .pairingAlreadyClaimed, .transferNotApproved, .transferCancelled, .offsetMismatch: 409
        case .limitExceeded, .sizeMismatch: 413
        case .checksumMismatch: 422
        case .rateLimited: 429
        case .insufficientStorage: 507
        case .internalError: 500
        }
    }

    public var httpStatus: HTTPResponse.Status {
        HTTPResponse.Status(code: httpStatusCode)
    }

    public var defaultRetryable: Bool {
        switch self {
        case .receivingPaused, .transferNotApproved, .offsetMismatch, .sizeMismatch,
             .checksumMismatch, .rateLimited, .internalError:
            true
        default:
            false
        }
    }
}

public enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case null

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.typeMismatch(
                JSONValue.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        }
    }
}

public struct ErrorEnvelope: Codable, Sendable, Equatable {
    public struct ErrorBody: Codable, Sendable, Equatable {
        public let code: ProtocolErrorCode
        public let message: String
        public let retryable: Bool
        public let details: [String: JSONValue]?

        public init(
            code: ProtocolErrorCode,
            message: String,
            retryable: Bool? = nil,
            details: [String: JSONValue]? = nil
        ) {
            self.code = code
            self.message = message
            self.retryable = retryable ?? code.defaultRetryable
            self.details = details
        }
    }

    public let error: ErrorBody

    public init(
        code: ProtocolErrorCode,
        message: String,
        retryable: Bool? = nil,
        details: [String: JSONValue]? = nil
    ) {
        self.error = ErrorBody(code: code, message: message, retryable: retryable, details: details)
    }
}

public struct ProtocolError: Error, Sendable, Equatable {
    public let code: ProtocolErrorCode
    public let message: String
    public let retryable: Bool
    public let details: [String: JSONValue]?

    public init(
        _ code: ProtocolErrorCode,
        message: String,
        retryable: Bool? = nil,
        details: [String: JSONValue]? = nil
    ) {
        self.code = code
        self.message = message
        self.retryable = retryable ?? code.defaultRetryable
        self.details = details
    }

    public var envelope: ErrorEnvelope {
        ErrorEnvelope(code: code, message: message, retryable: retryable, details: details)
    }
}
