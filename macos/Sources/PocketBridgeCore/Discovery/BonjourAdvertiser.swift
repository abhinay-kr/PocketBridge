import dnssd
import Foundation

public actor BonjourAdvertiser {
    public enum BonjourError: Error, Sendable {
        case dnsServiceError(DNSServiceErrorType)
        case invalidPort
        case invalidFingerprint
    }

    private var serviceRef: DNSServiceRef?
    private let dispatchQueue = DispatchQueue(label: "com.pocketbridge.bonjour")
    private var lastConfig: (deviceId: String, displayName: String, fingerprint: String, port: Int)?

    public init() {}

    public func start(
        deviceId: String,
        displayName: String,
        fingerprint: String,
        port: Int
    ) throws {
        guard port > 0 && port <= 65535 else { throw BonjourError.invalidPort }
        guard let fpHint = Fingerprint.shortHint(fingerprint, length: 16) else {
            throw BonjourError.invalidFingerprint
        }

        stop()

        let idShort = String(deviceId.lowercased().prefix(8))
        let instanceName = "PB-\(idShort)"
        let clampedName = Self.truncateUTF8(displayName, maxBytes: 48)

        var txtRecord = TXTRecordRef()
        TXTRecordCreate(&txtRecord, 0, nil)
        defer { TXTRecordDeallocate(&txtRecord) }

        let entries: [(String, String)] = [
            ("v", String(PocketBridgeConstants.protocolVersion)),
            ("id", deviceId.lowercased()),
            ("p", DevicePlatform.macos.rawValue),
            ("n", clampedName),
            ("fp", fpHint),
        ]
        for (key, value) in entries {
            let valueBytes = Array(value.utf8)
            let err = valueBytes.withUnsafeBytes { ptr in
                TXTRecordSetValue(&txtRecord, key, UInt8(valueBytes.count), ptr.baseAddress)
            }
            guard err == kDNSServiceErr_NoError else {
                throw BonjourError.dnsServiceError(err)
            }
        }

        let txtLen = TXTRecordGetLength(&txtRecord)
        let txtPtr = TXTRecordGetBytesPtr(&txtRecord)

        var newRef: DNSServiceRef?
        let err = DNSServiceRegister(
            &newRef,
            0,
            0,
            instanceName,
            PocketBridgeConstants.serviceType,
            "local.",
            nil,
            UInt16(port).bigEndian,
            txtLen,
            txtPtr,
            nil,
            nil
        )
        guard err == kDNSServiceErr_NoError, let registeredRef = newRef else {
            throw BonjourError.dnsServiceError(err)
        }
        let queueErr = DNSServiceSetDispatchQueue(registeredRef, dispatchQueue)
        if queueErr != kDNSServiceErr_NoError {
            DNSServiceRefDeallocate(registeredRef)
            throw BonjourError.dnsServiceError(queueErr)
        }
        self.serviceRef = registeredRef
        self.lastConfig = (deviceId: deviceId, displayName: displayName, fingerprint: fingerprint, port: port)
    }

    public func reregister() throws {
        guard let config = lastConfig else { return }
        try start(
            deviceId: config.deviceId,
            displayName: config.displayName,
            fingerprint: config.fingerprint,
            port: config.port
        )
    }

    public func stop() {
        if let ref = serviceRef {
            DNSServiceRefDeallocate(ref)
            serviceRef = nil
        }
    }

    private static func truncateUTF8(_ input: String, maxBytes: Int) -> String {
        var result = ""
        var used = 0
        for ch in input {
            let bytes = String(ch).utf8.count
            if used + bytes > maxBytes { break }
            result.append(ch)
            used += bytes
        }
        return result
    }
}
