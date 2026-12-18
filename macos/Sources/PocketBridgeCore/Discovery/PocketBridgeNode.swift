import Foundation
import Logging

public actor PocketBridgeNode {
    public let identity: DeviceIdentity
    public let trustedStore: TrustedDeviceStore
    public let preferencesStore: PreferencesStore
    public let pairingManager: PairingSessionManager
    public let server: PocketBridgeServer
    public let bonjour: BonjourAdvertiser

    private let bindHost: String
    private let enableBonjour: Bool
    private var boundPort: Int?

    public init(
        identity: DeviceIdentity,
        trustedStore: TrustedDeviceStore,
        preferencesStore: PreferencesStore,
        bindHost: String = "0.0.0.0",
        enableBonjour: Bool = true,
        pairingTTLSeconds: TimeInterval = PocketBridgeConstants.pairingTTLSeconds,
        pairingClock: @escaping @Sendable () -> Date = { Date() },
        logger: Logger = Logger(label: "com.pocketbridge.node")
    ) {
        self.identity = identity
        self.trustedStore = trustedStore
        self.preferencesStore = preferencesStore
        self.bindHost = bindHost
        self.enableBonjour = enableBonjour
        self.pairingManager = PairingSessionManager(
            identity: identity,
            trustedStore: trustedStore,
            preferencesStore: preferencesStore,
            ttlSeconds: pairingTTLSeconds,
            clock: pairingClock
        )
        self.server = PocketBridgeServer(
            host: bindHost,
            identity: identity,
            trustedStore: trustedStore,
            preferencesStore: preferencesStore,
            pairingManager: pairingManager,
            logger: logger
        )
        self.bonjour = BonjourAdvertiser()
    }

    public static func makePersistent(
        identityStore: any IdentityStore = KeychainIdentityStore(),
        directory: URL = AppPaths.dataDirectory(),
        bindHost: String = "0.0.0.0",
        enableBonjour: Bool = true
    ) async throws -> PocketBridgeNode {
        let identity = try await identityStore.loadOrCreate()
        let trusted = try TrustedDeviceStore.persistent(directory: directory)
        let prefs = try PreferencesStore.persistent(directory: directory)
        return PocketBridgeNode(
            identity: identity,
            trustedStore: trusted,
            preferencesStore: prefs,
            bindHost: bindHost,
            enableBonjour: enableBonjour
        )
    }

    public func start() async throws -> Int {
        let port = try await server.start()
        boundPort = port
        if enableBonjour {
            let prefs = await preferencesStore.preferences()
            try await bonjour.start(
                deviceId: identity.deviceIdString,
                displayName: prefs.displayName,
                fingerprint: identity.fingerprint,
                port: port
            )
        }
        return port
    }

    public func currentPort() -> Int? {
        boundPort
    }

    public func advertisedAddresses() -> [String] {
        if bindHost == "127.0.0.1" {
            return ["127.0.0.1"]
        }
        let lan = NetworkInterfaces.lanIPv4Addresses()
        return lan.isEmpty ? ["127.0.0.1"] : lan
    }

    public func startPairingSession() async throws -> QRPairingPayload {
        guard let port = boundPort else {
            throw PocketBridgeServer.ServerError.stoppedBeforeBinding
        }
        return try await pairingManager.startSession(addrs: advertisedAddresses(), port: port)
    }

    public func reregisterBonjour() async throws {
        guard enableBonjour else { return }
        try await bonjour.reregister()
    }

    public func stop() async {
        await bonjour.stop()
        await server.stop()
        boundPort = nil
    }
}
