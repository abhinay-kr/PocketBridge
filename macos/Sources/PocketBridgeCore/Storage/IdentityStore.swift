import Foundation
import Security

public protocol IdentityStore: Sendable {
    func load() async throws -> DeviceIdentity?
    func save(_ identity: DeviceIdentity) async throws
}

extension IdentityStore {
    public func loadOrCreate(deviceId: UUID = UUID()) async throws -> DeviceIdentity {
        if let existing = try await load() {
            return existing
        }
        let generated = try CertificateGenerator.generate(deviceId: deviceId)
        try await save(generated)
        return generated
    }
}

public actor InMemoryIdentityStore: IdentityStore {
    private var stored: DeviceIdentity?

    public init(_ initial: DeviceIdentity? = nil) {
        self.stored = initial
    }

    public func load() async throws -> DeviceIdentity? {
        stored
    }

    public func save(_ identity: DeviceIdentity) async throws {
        stored = identity
    }
}

/// Dev/test file-backed identity store (0600 JSON file under `directory/identity.json`).
public actor FileIdentityStore: IdentityStore {
    public let fileURL: URL

    public init(directory: URL = AppPaths.dataDirectory()) {
        self.fileURL = directory.appendingPathComponent("identity.json")
    }

    public func load() async throws -> DeviceIdentity? {
        try AtomicJSONFile.read(DeviceIdentity.self, from: fileURL)
    }

    public func save(_ identity: DeviceIdentity) async throws {
        try AtomicJSONFile.write(identity, to: fileURL, posixPermissions: 0o600)
    }
}

/// Login Keychain generic-password identity store holding a single JSON item.
public actor KeychainIdentityStore: IdentityStore {
    public enum KeychainError: Error, Sendable {
        case unexpectedStatus(OSStatus)
        case invalidData
    }

    public let service: String
    public let account: String

    public init(service: String = "com.pocketbridge.identity", account: String = "local-device") {
        self.service = service
        self.account = account
    }

    public func load() async throws -> DeviceIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data else {
            throw KeychainError.invalidData
        }
        return try JSONDecoder().decode(DeviceIdentity.self, from: data)
    }

    public func save(_ identity: DeviceIdentity) async throws {
        let data = try JSONEncoder().encode(identity)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(updateStatus)
        }
        var addQuery = matchQuery
        for (k, v) in attributes { addQuery[k] = v }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }
}
