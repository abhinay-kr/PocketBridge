import Foundation
import Testing
@testable import PocketBridgeCore

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date()) {
        self.current = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private struct TestHarness {
    let serverIdentity: DeviceIdentity
    let clientIdentity: DeviceIdentity
    let node: PocketBridgeNode
    let client: PairingClient
    let clock: MutableClock
    let port: Int

    static func start(pairingTTL: TimeInterval = 180) async throws -> TestHarness {
        let serverId = try CertificateGenerator.generate()
        let clientId = try CertificateGenerator.generate()
        let clock = MutableClock()
        let node = PocketBridgeNode(
            identity: serverId,
            trustedStore: TrustedDeviceStore.inMemory(),
            preferencesStore: PreferencesStore.inMemory(displayName: "Test MacBook"),
            bindHost: "127.0.0.1",
            enableBonjour: false,
            pairingTTLSeconds: pairingTTL,
            pairingClock: { clock.now() }
        )
        let port = try await node.start()
        let client = PairingClient(identity: clientId)
        return TestHarness(
            serverIdentity: serverId,
            clientIdentity: clientId,
            node: node,
            client: client,
            clock: clock,
            port: port
        )
    }

    func stop() async {
        await node.stop()
    }
}

@Test func loopbackHealthAndUnpairedRejection() async throws {
    let h = try await TestHarness.start()
    defer { Task { await h.stop() } }

    let health = try await h.client.health(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: h.serverIdentity.fingerprint
    )
    #expect(health.status == "ok")
    #expect(health.protocolVersion == 1)

    do {
        _ = try await h.client.getDevice(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: h.serverIdentity.fingerprint
        )
        Issue.record("Expected unpaired GET /v1/device to fail with 401")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 401)
        #expect(error.code == .untrustedDevice)
    }
}

@Test func loopbackFullPairingLifecycleAndUnpair() async throws {
    let h = try await TestHarness.start()
    defer { Task { await h.stop() } }

    let payload = try await h.node.startPairingSession()
    let pairResp = try await h.client.pair(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        pairingToken: payload.tok,
        name: "Pixel Test",
        platform: .android
    )
    #expect(pairResp.status == .pendingApproval)

    let localSAS = try SASCalculator.compute(
        hostFingerprint: payload.fp,
        clientFingerprint: h.clientIdentity.fingerprint,
        pairingToken: payload.tok
    )
    #expect(pairResp.sas == localSAS)

    // Still pending before approval
    let pending = try await h.client.pollPairStatus(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        requestId: pairResp.requestId,
        pairingToken: payload.tok
    )
    #expect(pending.status == .pendingApproval)
    #expect(pending.device == nil)

    // Approve on server
    try await h.node.pairingManager.approve(requestId: pairResp.requestId)

    let approved = try await h.client.pollPairStatus(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        requestId: pairResp.requestId,
        pairingToken: payload.tok
    )
    #expect(approved.status == .approved)
    #expect(approved.device?.certFingerprint == h.serverIdentity.fingerprint)

    // Paired GET /v1/device succeeds
    let info = try await h.client.getDevice(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp
    )
    #expect(info.deviceId == h.serverIdentity.deviceIdString)
    #expect(info.name == "Test MacBook")
    #expect(info.platform == .macos)

    // Wrong X-Device-Id rejected even with valid mTLS cert
    do {
        _ = try await h.client.getDevice(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: payload.fp,
            deviceIdHeader: UUID().uuidString.lowercased()
        )
        Issue.record("Expected wrong X-Device-Id to be rejected")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 401)
        #expect(error.code == .untrustedDevice)
    }

    // DELETE /v1/pair revokes trust
    try await h.client.unpair(host: "127.0.0.1", port: h.port, expectedFingerprint: payload.fp)

    do {
        _ = try await h.client.getDevice(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: payload.fp
        )
        Issue.record("Expected GET /v1/device after unpair to fail with 401")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 401)
        #expect(error.code == .untrustedDevice)
    }
}

@Test func pairingSecurityRejections() async throws {
    let h = try await TestHarness.start(pairingTTL: 180)
    defer { Task { await h.stop() } }

    let secondClientId = try CertificateGenerator.generate()
    let secondClient = PairingClient(identity: secondClientId)

    let payload = try await h.node.startPairingSession()

    // Body fingerprint mismatch -> 400
    let mismatchResp = try await h.client.rawPairRequest(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        request: PairRequest(
            pairingToken: payload.tok,
            deviceId: h.clientIdentity.deviceIdString,
            name: "Spoofer",
            platform: .android,
            certFingerprint: secondClientId.fingerprint
        )
    )
    #expect(mismatchResp.status == 400)
    let mismatchErr = try JSONDecoder().decode(ErrorEnvelope.self, from: mismatchResp.body)
    #expect(mismatchErr.error.code == .fingerprintMismatch)

    // First valid claim succeeds
    let claimed = try await h.client.pair(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        pairingToken: payload.tok,
        name: "First Device",
        platform: .android
    )

    // Second claim -> 409
    do {
        _ = try await secondClient.pair(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: payload.fp,
            pairingToken: payload.tok,
            name: "Second Device",
            platform: .android
        )
        Issue.record("Expected second claim to return 409")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 409)
        #expect(error.code == .pairingAlreadyClaimed)
    }

    // Poll with wrong token -> 401
    do {
        _ = try await h.client.pollPairStatus(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: payload.fp,
            requestId: claimed.requestId,
            pairingToken: "wrong-token"
        )
        Issue.record("Expected poll with wrong token to return 401")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 401)
        #expect(error.code == .invalidPairingToken)
    }

    // Client cancels pending pairing
    try await h.client.cancelPair(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        requestId: claimed.requestId,
        pairingToken: payload.tok
    )
    let afterCancel = try await h.client.pollPairStatus(
        host: "127.0.0.1",
        port: h.port,
        expectedFingerprint: payload.fp,
        requestId: claimed.requestId,
        pairingToken: payload.tok
    )
    #expect(afterCancel.status == .cancelled)

    // Rate limit lockout after 5 bad tokens
    let payload2 = try await h.node.startPairingSession()
    for attempt in 1...5 {
        do {
            _ = try await h.client.pair(
                host: "127.0.0.1",
                port: h.port,
                expectedFingerprint: payload2.fp,
                pairingToken: "bad-token-\(attempt)",
                name: "Attacker",
                platform: .android
            )
            Issue.record("Expected bad token attempt \(attempt) to fail")
        } catch let error as RemoteProtocolError {
            if attempt < 5 {
                #expect(error.httpStatus == 401)
                #expect(error.code == .invalidPairingToken)
            } else {
                #expect(error.httpStatus == 429)
                #expect(error.code == .rateLimited)
            }
        }
    }
    // Session is now dead even with correct token
    do {
        _ = try await h.client.pair(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: payload2.fp,
            pairingToken: payload2.tok,
            name: "Legit",
            platform: .android
        )
        Issue.record("Expected invalidated session to return 403")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 403)
        #expect(error.code == .pairingNotActive)
    }

    // Expired session rejected
    let payload3 = try await h.node.startPairingSession()
    h.clock.advance(by: 181)
    do {
        _ = try await h.client.pair(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: payload3.fp,
            pairingToken: payload3.tok,
            name: "Late",
            platform: .android
        )
        Issue.record("Expected expired session to be rejected")
    } catch let error as RemoteProtocolError {
        #expect(error.httpStatus == 403 || error.httpStatus == 401)
    }

    // Client pinned to wrong fingerprint throws
    let wrongPin = "sha256:" + String(repeating: "00", count: 32)
    do {
        _ = try await h.client.health(
            host: "127.0.0.1",
            port: h.port,
            expectedFingerprint: wrongPin
        )
        Issue.record("Expected wrong certificate pin to fail TLS handshake")
    } catch {
        // Expected TLS verification failure
        if let pinnedErr = error as? PinnedHTTPError {
            if case .tlsVerificationFailed = pinnedErr {
                // ok
            } else {
                Issue.record("Unexpected PinnedHTTPError: \(pinnedErr)")
            }
        }
    }
}
