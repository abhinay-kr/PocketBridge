import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import X509

public struct RawHTTPResponse: Sendable {
    public let status: Int
    public let headers: [(String, String)]
    public let body: Data

    public init(status: Int, headers: [(String, String)], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        let target = name.lowercased()
        return headers.first { $0.0.lowercased() == target }?.1
    }
}

public enum PinnedHTTPError: Error, Sendable {
    case invalidFingerprint
    case invalidResponse
    case timeout
    case tlsVerificationFailed(String)
}

public final class PinnedHTTPClient: Sendable {
    private let identity: DeviceIdentity
    private let eventLoopGroup: any EventLoopGroup
    private let ownsGroup: Bool
    private let timeout: Duration

    public init(
        identity: DeviceIdentity,
        eventLoopGroup: (any EventLoopGroup)? = nil,
        timeout: Duration = .seconds(10)
    ) {
        self.identity = identity
        if let eventLoopGroup {
            self.eventLoopGroup = eventLoopGroup
            self.ownsGroup = false
        } else {
            self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            self.ownsGroup = true
        }
        self.timeout = timeout
    }

    deinit {
        if ownsGroup {
            try? eventLoopGroup.syncShutdownGracefully()
        }
    }

    public func request(
        method: HTTPMethod,
        host: String,
        port: Int,
        path: String,
        headers: [(String, String)] = [],
        body: Data? = nil,
        expectedFingerprint: String
    ) async throws -> RawHTTPResponse {
        guard Fingerprint.isValid(expectedFingerprint) else {
            throw PinnedHTTPError.invalidFingerprint
        }

        let cert = try identity.nioCertificate()
        let key = try identity.nioPrivateKey()

        var tlsConfig = TLSConfiguration.makeClientConfiguration()
        tlsConfig.minimumTLSVersion = .tlsv12
        tlsConfig.maximumTLSVersion = .tlsv13
        tlsConfig.certificateVerification = .noHostnameVerification
        tlsConfig.certificateChain = [.certificate(cert)]
        tlsConfig.privateKey = .privateKey(key)
        tlsConfig.trustRoots = .certificates([])

        let sslContext = try NIOSSLContext(configuration: tlsConfig)
        let pinReason = LockedString()
        let expectedFp = expectedFingerprint
        let timeout = self.timeout
        let group = self.eventLoopGroup
        return try await withThrowingTaskGroup(of: RawHTTPResponse.self) { taskGroup in
            taskGroup.addTask {
                do {
                    let bootstrap = ClientBootstrap(group: group)
                        .connectTimeout(.nanoseconds(Int64(timeout.components.seconds) * 1_000_000_000))
                        .channelInitializer { channel in
                            do {
                                let sslHandler = try NIOSSLClientHandler(
                                    context: sslContext,
                                    serverHostname: nil,
                                    customVerificationCallback: { certificates, promise in
                                        guard certificates.count == 1 else {
                                            pinReason.set("expected single certificate, got \(certificates.count)")
                                            promise.succeed(.failed)
                                            return
                                        }
                                        do {
                                            let der = try certificates[0].toDERBytes()
                                            let x509 = try Certificate(derEncoded: der)
                                            let now = Date()
                                            guard now >= x509.notValidBefore && now <= x509.notValidAfter else {
                                                pinReason.set("peer certificate expired or not yet valid")
                                                promise.succeed(.failed)
                                                return
                                            }
                                            let actualFp = Fingerprint.compute(derBytes: der)
                                            guard ConstantTime.equals(actualFp, expectedFp) else {
                                                pinReason.set("fingerprint mismatch")
                                                promise.succeed(.failed)
                                                return
                                            }
                                            promise.succeed(.certificateVerified)
                                        } catch {
                                            pinReason.set("failed to parse peer certificate")
                                            promise.succeed(.failed)
                                        }
                                    }
                                )
                                try channel.pipeline.syncOperations.addHandler(sslHandler)
                            } catch {
                                return channel.eventLoop.makeFailedFuture(error)
                            }
                            return channel.pipeline.addHTTPClientHandlers()
                        }

                    let asyncChannel: NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart> =
                        try await bootstrap.connect(host: host, port: port).flatMapThrowing { channel in
                            try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(
                                wrappingChannelSynchronously: channel
                            )
                        }.get()

                    return try await asyncChannel.executeThenClose { inbound, outbound in
                        var httpHeaders = HTTPHeaders()
                        let hostHeader = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
                        httpHeaders.add(name: "Host", value: hostHeader)
                        httpHeaders.add(name: "Connection", value: "close")
                        for (name, value) in headers {
                            httpHeaders.replaceOrAdd(name: name, value: value)
                        }
                        if let body {
                            httpHeaders.replaceOrAdd(name: "Content-Length", value: String(body.count))
                        }

                        let head = HTTPRequestHead(
                            version: .http1_1,
                            method: method,
                            uri: path,
                            headers: httpHeaders
                        )
                        try await outbound.write(.head(head))
                        if let body, !body.isEmpty {
                            var buffer = ByteBufferAllocator().buffer(capacity: body.count)
                            buffer.writeBytes(body)
                            try await outbound.write(.body(.byteBuffer(buffer)))
                        }
                        try await outbound.write(.end(nil))

                        var responseHead: HTTPResponseHead?
                        var responseData = Data()
                        for try await part in inbound {
                            switch part {
                            case .head(let h):
                                responseHead = h
                            case .body(var buf):
                                if let bytes = buf.readBytes(length: buf.readableBytes) {
                                    responseData.append(contentsOf: bytes)
                                }
                            case .end:
                                guard let finalHead = responseHead else {
                                    throw PinnedHTTPError.invalidResponse
                                }
                                let headerPairs = finalHead.headers.map { ($0.name, $0.value) }
                                return RawHTTPResponse(
                                    status: Int(finalHead.status.code),
                                    headers: headerPairs,
                                    body: responseData
                                )
                            }
                        }
                        throw PinnedHTTPError.invalidResponse
                    }
                } catch {
                    if let reason = pinReason.get() {
                        throw PinnedHTTPError.tlsVerificationFailed(reason)
                    }
                    throw error
                }
            }

            taskGroup.addTask {
                try await Task.sleep(for: timeout)
                throw PinnedHTTPError.timeout
            }

            guard let first = try await taskGroup.next() else {
                throw PinnedHTTPError.invalidResponse
            }
            taskGroup.cancelAll()
            return first
        }
    }
}

private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
