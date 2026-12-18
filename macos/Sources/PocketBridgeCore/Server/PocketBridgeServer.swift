import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTLS
import Logging
import NIOCore
import NIOSSL
import X509

public actor PocketBridgeServer {
    public enum ServerError: Error, Sendable {
        case alreadyRunning
        case failedToReadBoundPort
        case stoppedBeforeBinding
    }

    private let host: String
    private let identity: DeviceIdentity
    private let trustedStore: TrustedDeviceStore
    private let preferencesStore: PreferencesStore
    private let pairingManager: PairingSessionManager
    private let logger: Logger

    private var serverTask: Task<Void, Never>?
    private var boundPort: Int?

    public init(
        host: String = "0.0.0.0",
        identity: DeviceIdentity,
        trustedStore: TrustedDeviceStore,
        preferencesStore: PreferencesStore,
        pairingManager: PairingSessionManager,
        logger: Logger = Logger(label: "com.pocketbridge.server")
    ) {
        self.host = host
        self.identity = identity
        self.trustedStore = trustedStore
        self.preferencesStore = preferencesStore
        self.pairingManager = pairingManager
        self.logger = logger
    }

    public func currentPort() -> Int? {
        boundPort
    }

    public func start() async throws -> Int {
        guard serverTask == nil else { throw ServerError.alreadyRunning }

        let cert = try identity.nioCertificate()
        let key = try identity.nioPrivateKey()

        var tlsConfig = TLSConfiguration.makeServerConfigurationWithMTLS(
            certificateChain: [.certificate(cert)],
            privateKey: .privateKey(key),
            trustRoots: .certificates([])
        )
        tlsConfig.minimumTLSVersion = .tlsv12
        tlsConfig.maximumTLSVersion = .tlsv13
        tlsConfig.cipherSuites = "ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-ECDSA-AES128-GCM-SHA256"
        tlsConfig.certificateVerification = .noHostnameVerification
        tlsConfig.sendCANameList = false

        let tlsChannelConfig = TLSChannelConfiguration(
            tlsConfiguration: tlsConfig,
            customAsyncVerificationCallback: { certificates in
                guard certificates.count == 1 else {
                    return .failed
                }
                do {
                    let der = try certificates[0].toDERBytes()
                    let x509 = try Certificate(derEncoded: der)
                    let now = Date()
                    guard now >= x509.notValidBefore && now <= x509.notValidAfter else {
                        return .failed
                    }
                    return .certificateVerified
                } catch {
                    return .failed
                }
            }
        )

        let router = buildRouter()
        let app = try Application(
            router: router,
            server: .tls(.http1(), configuration: tlsChannelConfig),
            configuration: .init(address: .hostname(host, port: 0)),
            logger: logger
        )

        let port: Int = try await withCheckedThrowingContinuation { continuation in
            let resumed = LockedFlag()
            let configuredApp = Application(
                responder: app.responder,
                server: app.server,
                configuration: app.configuration,
                onServerRunning: { channel in
                    let actualPort = channel.localAddress?.port
                    if resumed.trySet() {
                        if let actualPort {
                            continuation.resume(returning: actualPort)
                        } else {
                            continuation.resume(throwing: ServerError.failedToReadBoundPort)
                        }
                    }
                    Task { await self.recordBoundPort(actualPort) }
                },
                logger: self.logger
            )

            self.serverTask = Task {
                do {
                    try await configuredApp.runService()
                    if resumed.trySet() {
                        continuation.resume(throwing: ServerError.stoppedBeforeBinding)
                    }
                } catch {
                    if resumed.trySet() {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
        boundPort = port
        return port
    }

    private func recordBoundPort(_ port: Int?) {
        self.boundPort = port
    }

    public func stop() async {
        serverTask?.cancel()
        if let task = serverTask {
            _ = await task.value
        }
        serverTask = nil
        boundPort = nil
    }

    private func buildRouter() -> Router<PBRequestContext> {
        let router = Router(context: PBRequestContext.self)
        router.add(middleware: PeerIdentityMiddleware())

        let v1 = router.group("v1")

        // GET /v1/health — requires PB cert via mTLS, no prior pairing
        v1.get("health") { _, context in
            try PBResponseEncoder.json(HealthResponse(), status: .ok, context: context)
        }

        // POST /v1/pair — unpaired peer with active pairingToken
        let pairingManager = self.pairingManager
        v1.post("pair") { request, context in
            guard let peerFp = context.peerFingerprint else {
                return PBResponseEncoder.error(
                    ProtocolError(.untrustedDevice, message: "Missing peer certificate."),
                    context: context
                )
            }
            let pairRequest: PairRequest
            do {
                let body = try await request.body.collect(upTo: 16 * 1024)
                pairRequest = try JSONDecoder().decode(PairRequest.self, from: body)
            } catch {
                return PBResponseEncoder.error(
                    ProtocolError(.badRequest, message: "Invalid JSON pairing request."),
                    context: context
                )
            }
            do {
                let response = try await pairingManager.claim(
                    pairRequest,
                    peerFingerprint: peerFp,
                    remoteHost: context.remoteIPAddress
                )
                return try PBResponseEncoder.json(response, status: .accepted, context: context)
            } catch let error as ProtocolError {
                return PBResponseEncoder.error(error, context: context)
            } catch {
                return PBResponseEncoder.error(
                    ProtocolError(.internalError, message: "Internal pairing error."),
                    context: context
                )
            }
        }

        // GET /v1/pair/{requestId}
        let pairingTokenHeader = HTTPField.Name("X-Pairing-Token")!
        v1.get("pair/:requestId") { request, context in
            guard let peerFp = context.peerFingerprint else {
                return PBResponseEncoder.error(
                    ProtocolError(.untrustedDevice, message: "Missing peer certificate."),
                    context: context
                )
            }
            guard let requestId = context.parameters.get("requestId") else {
                return PBResponseEncoder.error(
                    ProtocolError(.badRequest, message: "Missing requestId."),
                    context: context
                )
            }
            guard let token = request.headers[pairingTokenHeader], !token.isEmpty else {
                return PBResponseEncoder.error(
                    ProtocolError(.invalidPairingToken, message: "Missing X-Pairing-Token header."),
                    context: context
                )
            }
            do {
                let response = try await pairingManager.status(
                    requestId: requestId,
                    pairingToken: token,
                    peerFingerprint: peerFp
                )
                return try PBResponseEncoder.json(response, status: .ok, context: context)
            } catch let error as ProtocolError {
                return PBResponseEncoder.error(error, context: context)
            }
        }

        // DELETE /v1/pair/{requestId}
        v1.delete("pair/:requestId") { request, context in
            guard let peerFp = context.peerFingerprint else {
                return PBResponseEncoder.error(
                    ProtocolError(.untrustedDevice, message: "Missing peer certificate."),
                    context: context
                )
            }
            guard let requestId = context.parameters.get("requestId") else {
                return PBResponseEncoder.error(
                    ProtocolError(.badRequest, message: "Missing requestId."),
                    context: context
                )
            }
            guard let token = request.headers[pairingTokenHeader], !token.isEmpty else {
                return PBResponseEncoder.error(
                    ProtocolError(.invalidPairingToken, message: "Missing X-Pairing-Token header."),
                    context: context
                )
            }
            do {
                try await pairingManager.cancel(
                    requestId: requestId,
                    pairingToken: token,
                    peerFingerprint: peerFp
                )
                return Response(status: .noContent)
            } catch let error as ProtocolError {
                return PBResponseEncoder.error(error, context: context)
            }
        }

        // Paired routes (mTLS pinned + X-Device-Id checked before reading body)
        let paired = v1.group()
        paired.add(middleware: TrustedPeerMiddleware(trustedStore: trustedStore))

        let identity = self.identity
        let preferencesStore = self.preferencesStore
        let trustedStore = self.trustedStore

        paired.get("device") { _, context in
            if let device = context.trustedDevice {
                try? await trustedStore.touch(deviceId: device.deviceId, host: context.remoteIPAddress)
            }
            let prefs = await preferencesStore.preferences()
            let info = DeviceInfoResponse(
                deviceId: identity.deviceIdString,
                name: prefs.displayName,
                platform: .macos
            )
            return try PBResponseEncoder.json(info, status: .ok, context: context)
        }

        paired.delete("pair") { _, context in
            guard let device = context.trustedDevice else {
                return PBResponseEncoder.error(
                    ProtocolError(.untrustedDevice, message: "Device is not paired."),
                    context: context
                )
            }
            try await trustedStore.remove(deviceId: device.deviceId)
            return Response(status: .noContent)
        }

        return router
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
