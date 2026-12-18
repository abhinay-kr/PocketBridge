import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

public struct PBRequestContext: RequestContext {
    public var coreContext: CoreRequestContextStorage
    public let channel: any Channel
    public var peerFingerprint: String?
    public var trustedDevice: TrustedDevice?

    public init(source: ApplicationRequestContextSource) {
        self.coreContext = .init(source: source)
        self.channel = source.channel
    }

    public var remoteIPAddress: String? {
        channel.remoteAddress?.ipAddress
    }
}

public enum PBResponseEncoder {
    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return enc
    }()

    public static func json<T: Encodable>(
        _ value: T,
        status: HTTPResponse.Status = .ok,
        context: PBRequestContext
    ) throws -> Response {
        let data = try encoder.encode(value)
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        var headers = HTTPFields()
        headers[.contentType] = "application/json; charset=utf-8"
        return Response(status: status, headers: headers, body: .init(byteBuffer: buffer))
    }

    public static func error(_ error: ProtocolError, context: PBRequestContext) -> Response {
        do {
            return try json(error.envelope, status: error.code.httpStatus, context: context)
        } catch {
            var buffer = ByteBufferAllocator().buffer(capacity: 64)
            buffer.writeString(#"{"error":{"code":"PB_INTERNAL_ERROR","message":"Encoding failure","retryable":true}}"#)
            var headers = HTTPFields()
            headers[.contentType] = "application/json; charset=utf-8"
            return Response(status: .internalServerError, headers: headers, body: .init(byteBuffer: buffer))
        }
    }
}

public struct PeerIdentityMiddleware: RouterMiddleware {
    public typealias Context = PBRequestContext

    public init() {}

    public func handle(
        _ request: Request,
        context: PBRequestContext,
        next: (Request, PBRequestContext) async throws -> Response
    ) async throws -> Response {
        var ctx = context
        do {
            guard let peerCert = try await context.channel.nioSSL_peerCertificate().get() else {
                return PBResponseEncoder.error(
                    ProtocolError(.untrustedDevice, message: "Client certificate required."),
                    context: ctx
                )
            }
            let der = try peerCert.toDERBytes()
            ctx.peerFingerprint = Fingerprint.compute(derBytes: der)
        } catch {
            return PBResponseEncoder.error(
                ProtocolError(.untrustedDevice, message: "Unable to read peer TLS certificate."),
                context: ctx
            )
        }
        return try await next(request, ctx)
    }
}

public struct TrustedPeerMiddleware: RouterMiddleware {
    public typealias Context = PBRequestContext
    private let trustedStore: TrustedDeviceStore

    public init(trustedStore: TrustedDeviceStore) {
        self.trustedStore = trustedStore
    }

    public func handle(
        _ request: Request,
        context: PBRequestContext,
        next: (Request, PBRequestContext) async throws -> Response
    ) async throws -> Response {
        var ctx = context
        guard let fingerprint = ctx.peerFingerprint else {
            return PBResponseEncoder.error(
                ProtocolError(.untrustedDevice, message: "Missing peer certificate fingerprint."),
                context: ctx
            )
        }
        guard let device = await trustedStore.device(byFingerprint: fingerprint) else {
            return PBResponseEncoder.error(
                ProtocolError(.untrustedDevice, message: "Device is not paired."),
                context: ctx
            )
        }
        let headerName = HTTPField.Name("X-Device-Id")!
        guard let claimedId = request.headers[headerName]?.lowercased(),
              ConstantTime.equals(claimedId, device.deviceId)
        else {
            return PBResponseEncoder.error(
                ProtocolError(.untrustedDevice, message: "X-Device-Id does not match paired device."),
                context: ctx
            )
        }
        ctx.trustedDevice = device
        return try await next(request, ctx)
    }
}
