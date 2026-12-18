import Foundation
import NIOHTTP1

public struct RemoteProtocolError: Error, Sendable, Equatable {
    public let httpStatus: Int
    public let envelope: ErrorEnvelope

    public var code: ProtocolErrorCode { envelope.error.code }
    public var message: String { envelope.error.message }
}

public final class PairingClient: Sendable {
    private let identity: DeviceIdentity
    private let http: PinnedHTTPClient

    public init(identity: DeviceIdentity, http: PinnedHTTPClient? = nil) {
        self.identity = identity
        self.http = http ?? PinnedHTTPClient(identity: identity)
    }

    public func health(host: String, port: Int, expectedFingerprint: String) async throws -> HealthResponse {
        let resp = try await http.request(
            method: .GET,
            host: host,
            port: port,
            path: "/v1/health",
            expectedFingerprint: expectedFingerprint
        )
        return try decode(HealthResponse.self, from: resp, expected: 200)
    }

    public func pair(
        host: String,
        port: Int,
        expectedFingerprint: String,
        pairingToken: String,
        name: String,
        platform: DevicePlatform = .macos,
        listenPort: Int = 0
    ) async throws -> PairResponse {
        let payload = PairRequest(
            pairingToken: pairingToken,
            deviceId: identity.deviceIdString,
            name: name,
            platform: platform,
            certFingerprint: identity.fingerprint,
            listenPort: listenPort
        )
        let body = try JSONEncoder().encode(payload)
        let resp = try await http.request(
            method: .POST,
            host: host,
            port: port,
            path: "/v1/pair",
            headers: [
                ("Content-Type", "application/json; charset=utf-8"),
                ("X-Protocol-Version", "1"),
            ],
            body: body,
            expectedFingerprint: expectedFingerprint
        )
        return try decode(PairResponse.self, from: resp, expected: 202)
    }

    public func pollPairStatus(
        host: String,
        port: Int,
        expectedFingerprint: String,
        requestId: String,
        pairingToken: String
    ) async throws -> PairStatusResponse {
        let resp = try await http.request(
            method: .GET,
            host: host,
            port: port,
            path: "/v1/pair/\(requestId)",
            headers: [
                ("X-Pairing-Token", pairingToken),
                ("X-Protocol-Version", "1"),
            ],
            expectedFingerprint: expectedFingerprint
        )
        return try decode(PairStatusResponse.self, from: resp, expected: 200)
    }

    public func cancelPair(
        host: String,
        port: Int,
        expectedFingerprint: String,
        requestId: String,
        pairingToken: String
    ) async throws {
        let resp = try await http.request(
            method: .DELETE,
            host: host,
            port: port,
            path: "/v1/pair/\(requestId)",
            headers: [
                ("X-Pairing-Token", pairingToken),
                ("X-Protocol-Version", "1"),
            ],
            expectedFingerprint: expectedFingerprint
        )
        guard resp.status == 204 else {
            throw decodeError(from: resp)
        }
    }

    public func getDevice(
        host: String,
        port: Int,
        expectedFingerprint: String,
        deviceIdHeader: String? = nil
    ) async throws -> DeviceInfoResponse {
        let resp = try await http.request(
            method: .GET,
            host: host,
            port: port,
            path: "/v1/device",
            headers: [
                ("X-Device-Id", deviceIdHeader ?? identity.deviceIdString),
                ("X-Protocol-Version", "1"),
            ],
            expectedFingerprint: expectedFingerprint
        )
        return try decode(DeviceInfoResponse.self, from: resp, expected: 200)
    }

    public func unpair(
        host: String,
        port: Int,
        expectedFingerprint: String
    ) async throws {
        let resp = try await http.request(
            method: .DELETE,
            host: host,
            port: port,
            path: "/v1/pair",
            headers: [
                ("X-Device-Id", identity.deviceIdString),
                ("X-Protocol-Version", "1"),
            ],
            expectedFingerprint: expectedFingerprint
        )
        guard resp.status == 204 else {
            throw decodeError(from: resp)
        }
    }

    /// Exposed for negative tests sending custom bodies (e.g., mismatched fingerprint).
    public func rawPairRequest(
        host: String,
        port: Int,
        expectedFingerprint: String,
        request: PairRequest
    ) async throws -> RawHTTPResponse {
        let body = try JSONEncoder().encode(request)
        return try await http.request(
            method: .POST,
            host: host,
            port: port,
            path: "/v1/pair",
            headers: [
                ("Content-Type", "application/json; charset=utf-8"),
                ("X-Protocol-Version", "1"),
            ],
            body: body,
            expectedFingerprint: expectedFingerprint
        )
    }

    private func decode<T: Decodable>(_ type: T.Type, from resp: RawHTTPResponse, expected: Int) throws -> T {
        guard resp.status == expected else {
            throw decodeError(from: resp)
        }
        return try JSONDecoder().decode(T.self, from: resp.body)
    }

    private func decodeError(from resp: RawHTTPResponse) -> Error {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: resp.body) {
            return RemoteProtocolError(httpStatus: resp.status, envelope: envelope)
        }
        return PinnedHTTPError.invalidResponse
    }
}
