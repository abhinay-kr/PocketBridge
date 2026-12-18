import Foundation

public struct TrustedDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceId }
    public let deviceId: String
    public var name: String
    public let platform: DevicePlatform
    public let certFingerprint: String
    public let pairedAt: String
    public var lastSeenAt: String
    public var lastKnownHost: String?
    public var lastKnownPort: Int?

    public init(
        deviceId: String,
        name: String,
        platform: DevicePlatform,
        certFingerprint: String,
        pairedAt: String,
        lastSeenAt: String,
        lastKnownHost: String? = nil,
        lastKnownPort: Int? = nil
    ) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.certFingerprint = certFingerprint
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
        self.lastKnownHost = lastKnownHost
        self.lastKnownPort = lastKnownPort
    }
}

private struct TrustedDevicesFile: Codable, Sendable {
    var schemaVersion: Int = 1
    var devices: [TrustedDevice] = []
}

public actor TrustedDeviceStore {
    private let fileURL: URL?
    private var devicesById: [String: TrustedDevice] = [:]

    public init(fileURL: URL? = nil) throws {
        self.fileURL = fileURL
        if let fileURL, let loaded = try AtomicJSONFile.read(TrustedDevicesFile.self, from: fileURL) {
            for device in loaded.devices {
                devicesById[device.deviceId] = device
            }
        }
    }

    public static func persistent(directory: URL = AppPaths.dataDirectory()) throws -> TrustedDeviceStore {
        try TrustedDeviceStore(fileURL: directory.appendingPathComponent("trusted-devices.json"))
    }

    public static func inMemory() -> TrustedDeviceStore {
        try! TrustedDeviceStore(fileURL: nil)
    }

    public func allDevices() -> [TrustedDevice] {
        devicesById.values.sorted { $0.pairedAt < $1.pairedAt }
    }

    public func device(byId deviceId: String) -> TrustedDevice? {
        devicesById[deviceId]
    }

    public func device(byFingerprint fingerprint: String) -> TrustedDevice? {
        devicesById.values.first { ConstantTime.equals($0.certFingerprint, fingerprint) }
    }

    public func upsert(_ device: TrustedDevice) throws {
        devicesById[device.deviceId] = device
        try persist()
    }

    @discardableResult
    public func remove(deviceId: String) throws -> TrustedDevice? {
        let removed = devicesById.removeValue(forKey: deviceId)
        if removed != nil {
            try persist()
        }
        return removed
    }

    public func touch(deviceId: String, host: String? = nil, port: Int? = nil, at now: Date = Date()) throws {
        guard var device = devicesById[deviceId] else { return }
        device.lastSeenAt = RFC3339.format(now)
        if let host { device.lastKnownHost = host }
        if let port, port > 0 { device.lastKnownPort = port }
        devicesById[deviceId] = device
        try persist()
    }

    private func persist() throws {
        guard let fileURL else { return }
        let file = TrustedDevicesFile(schemaVersion: 1, devices: allDevices())
        try AtomicJSONFile.write(file, to: fileURL, posixPermissions: 0o600)
    }
}
