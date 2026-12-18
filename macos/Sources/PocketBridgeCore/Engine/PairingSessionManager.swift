import Foundation

public enum PairingEvent: Sendable, Equatable {
    case sessionStarted(QRPairingPayload)
    case claimed(requestId: String, name: String, platform: DevicePlatform, sas: String)
    case approved(TrustedDevice)
    case rejected(requestId: String)
    case expired
    case cancelled(requestId: String)
}

public actor PairingSessionManager {
    private struct ActiveSession {
        let token: String
        let createdAt: Date
        let expiresAt: Date
        var failedAttempts: Int = 0
        var claimedRequestId: String?
    }

    private struct ClaimRecord {
        let requestId: String
        let token: String
        let peerDeviceId: String
        let peerName: String
        let peerPlatform: DevicePlatform
        let peerFingerprint: String
        let peerListenPort: Int
        let sas: String
        let expiresAt: Date
        var status: PairingStatus
        var peerRemoteHost: String?
        var completedAt: Date?
    }

    private let identity: DeviceIdentity
    private let trustedStore: TrustedDeviceStore
    private let preferencesStore: PreferencesStore
    private let ttlSeconds: TimeInterval
    private let maxFailedAttempts: Int
    private let terminalRetentionSeconds: TimeInterval
    private let clock: @Sendable () -> Date

    private var activeSession: ActiveSession?
    private var claims: [String: ClaimRecord] = [:]
    private var continuations: [UUID: AsyncStream<PairingEvent>.Continuation] = [:]

    public init(
        identity: DeviceIdentity,
        trustedStore: TrustedDeviceStore,
        preferencesStore: PreferencesStore,
        ttlSeconds: TimeInterval = PocketBridgeConstants.pairingTTLSeconds,
        maxFailedAttempts: Int = PocketBridgeConstants.maxFailedPairingAttempts,
        terminalRetentionSeconds: TimeInterval = 60,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.identity = identity
        self.trustedStore = trustedStore
        self.preferencesStore = preferencesStore
        self.ttlSeconds = ttlSeconds
        self.maxFailedAttempts = maxFailedAttempts
        self.terminalRetentionSeconds = terminalRetentionSeconds
        self.clock = clock
    }

    public func events() -> AsyncStream<PairingEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func emit(_ event: PairingEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    public func startSession(addrs: [String], port: Int) async throws -> QRPairingPayload {
        pruneExpired()
        let now = clock()
        let expiresAt = now.addingTimeInterval(ttlSeconds)
        let token = RandomBytes.pairingToken()
        activeSession = ActiveSession(token: token, createdAt: now, expiresAt: expiresAt)

        let displayName = await preferencesStore.preferences().displayName
        let payload = QRPairingPayload(
            v: PocketBridgeConstants.protocolVersion,
            id: identity.deviceIdString,
            n: displayName,
            p: .macos,
            addrs: addrs,
            port: port,
            fp: identity.fingerprint,
            tok: token,
            exp: Int64(expiresAt.timeIntervalSince1970)
        )
        emit(.sessionStarted(payload))
        return payload
    }

    public func cancelActiveSession() {
        guard activeSession != nil else { return }
        if let reqId = activeSession?.claimedRequestId, var claim = claims[reqId], claim.status == .pendingApproval {
            claim.status = .cancelled
            claim.completedAt = clock()
            claims[reqId] = claim
            emit(.cancelled(requestId: reqId))
        }
        activeSession = nil
    }

    public func claim(
        _ request: PairRequest,
        peerFingerprint: String,
        remoteHost: String? = nil
    ) throws -> PairResponse {
        pruneExpired()
        let now = clock()

        guard var session = activeSession else {
            throw ProtocolError(.pairingNotActive, message: "No active pairing session on this device.")
        }
        if now >= session.expiresAt {
            activeSession = nil
            emit(.expired)
            throw ProtocolError(.invalidPairingToken, message: "Pairing session has expired.")
        }

        guard ConstantTime.equals(request.pairingToken, session.token) else {
            session.failedAttempts += 1
            if session.failedAttempts >= maxFailedAttempts {
                activeSession = nil
                emit(.expired)
                throw ProtocolError(.rateLimited, message: "Too many failed pairing attempts; session invalidated.")
            }
            activeSession = session
            throw ProtocolError(.invalidPairingToken, message: "Invalid pairing token.")
        }

        guard ConstantTime.equals(request.certFingerprint, peerFingerprint) else {
            throw ProtocolError(.fingerprintMismatch, message: "Certificate fingerprint does not match TLS peer.")
        }
        guard UUID(uuidString: request.deviceId) != nil else {
            throw ProtocolError(.badRequest, message: "deviceId must be a valid UUID.")
        }
        let trimmedName = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.utf8.count <= 48 else {
            throw ProtocolError(.badRequest, message: "name must be 1..48 UTF-8 bytes.")
        }
        guard request.listenPort >= 0 && request.listenPort <= 65535 else {
            throw ProtocolError(.badRequest, message: "listenPort must be in 0..65535.")
        }

        if session.claimedRequestId != nil {
            throw ProtocolError(.pairingAlreadyClaimed, message: "This pairing session has already been claimed.")
        }

        let sas: String
        do {
            sas = try SASCalculator.compute(
                hostFingerprint: identity.fingerprint,
                clientFingerprint: peerFingerprint,
                pairingToken: session.token
            )
        } catch {
            throw ProtocolError(.badRequest, message: "Invalid fingerprint format.")
        }

        let requestId = UUID().uuidString.lowercased()
        let claimExpiresAt = now.addingTimeInterval(ttlSeconds)
        let record = ClaimRecord(
            requestId: requestId,
            token: session.token,
            peerDeviceId: request.deviceId.lowercased(),
            peerName: trimmedName,
            peerPlatform: request.platform,
            peerFingerprint: peerFingerprint,
            peerListenPort: request.listenPort,
            sas: sas,
            expiresAt: claimExpiresAt,
            status: .pendingApproval,
            peerRemoteHost: remoteHost
        )
        session.claimedRequestId = requestId
        activeSession = session
        claims[requestId] = record

        emit(.claimed(requestId: requestId, name: trimmedName, platform: request.platform, sas: sas))

        return PairResponse(
            requestId: requestId,
            status: .pendingApproval,
            sas: sas,
            expiresAt: RFC3339.format(claimExpiresAt)
        )
    }

    public func status(
        requestId: String,
        pairingToken: String,
        peerFingerprint: String
    ) async throws -> PairStatusResponse {
        pruneExpired()
        guard let record = claims[requestId.lowercased()] else {
            throw ProtocolError(.notFound, message: "Unknown pairing requestId.")
        }
        guard ConstantTime.equals(pairingToken, record.token),
              ConstantTime.equals(peerFingerprint, record.peerFingerprint)
        else {
            throw ProtocolError(.invalidPairingToken, message: "Pairing token or peer certificate mismatch.")
        }

        if record.status == .approved {
            let displayName = await preferencesStore.preferences().displayName
            return PairStatusResponse(
                requestId: record.requestId,
                status: .approved,
                device: PairedDeviceDTO(
                    deviceId: identity.deviceIdString,
                    name: displayName,
                    platform: .macos,
                    certFingerprint: identity.fingerprint
                )
            )
        }
        return PairStatusResponse(requestId: record.requestId, status: record.status)
    }

    public func cancel(
        requestId: String,
        pairingToken: String,
        peerFingerprint: String
    ) throws {
        pruneExpired()
        let key = requestId.lowercased()
        guard var record = claims[key] else {
            throw ProtocolError(.notFound, message: "Unknown pairing requestId.")
        }
        guard ConstantTime.equals(pairingToken, record.token),
              ConstantTime.equals(peerFingerprint, record.peerFingerprint)
        else {
            throw ProtocolError(.invalidPairingToken, message: "Pairing token or peer certificate mismatch.")
        }
        if record.status == .pendingApproval {
            record.status = .cancelled
            record.completedAt = clock()
            claims[key] = record
            if activeSession?.claimedRequestId == key {
                activeSession = nil
            }
            emit(.cancelled(requestId: key))
        }
    }

    @discardableResult
    public func approve(requestId: String) async throws -> TrustedDevice {
        pruneExpired()
        let key = requestId.lowercased()
        guard var record = claims[key] else {
            throw ProtocolError(.notFound, message: "Unknown pairing requestId.")
        }
        guard record.status == .pendingApproval else {
            throw ProtocolError(.pairingNotActive, message: "Pairing request is no longer pending approval.")
        }
        let now = clock()
        let nowStr = RFC3339.format(now)
        let trusted = TrustedDevice(
            deviceId: record.peerDeviceId,
            name: record.peerName,
            platform: record.peerPlatform,
            certFingerprint: record.peerFingerprint,
            pairedAt: nowStr,
            lastSeenAt: nowStr,
            lastKnownHost: record.peerRemoteHost,
            lastKnownPort: record.peerListenPort > 0 ? record.peerListenPort : nil
        )
        try await trustedStore.upsert(trusted)
        record.status = .approved
        record.completedAt = now
        claims[key] = record
        if activeSession?.claimedRequestId == key {
            activeSession = nil
        }
        emit(.approved(trusted))
        return trusted
    }

    public func reject(requestId: String) throws {
        pruneExpired()
        let key = requestId.lowercased()
        guard var record = claims[key] else {
            throw ProtocolError(.notFound, message: "Unknown pairing requestId.")
        }
        guard record.status == .pendingApproval else {
            throw ProtocolError(.pairingNotActive, message: "Pairing request is no longer pending approval.")
        }
        record.status = .rejected
        record.completedAt = clock()
        claims[key] = record
        if activeSession?.claimedRequestId == key {
            activeSession = nil
        }
        emit(.rejected(requestId: key))
    }

    private func pruneExpired() {
        let now = clock()
        if let session = activeSession, session.claimedRequestId == nil, now >= session.expiresAt {
            activeSession = nil
            emit(.expired)
        }
        for (key, var record) in claims {
            if record.status == .pendingApproval && now >= record.expiresAt {
                record.status = .expired
                record.completedAt = now
                claims[key] = record
                if activeSession?.claimedRequestId == key {
                    activeSession = nil
                }
                emit(.expired)
            } else if let completedAt = record.completedAt,
                      now.timeIntervalSince(completedAt) > terminalRetentionSeconds
            {
                claims.removeValue(forKey: key)
            }
        }
    }
}
