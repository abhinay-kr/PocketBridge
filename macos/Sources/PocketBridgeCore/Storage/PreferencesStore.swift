import Foundation

public struct AppPreferences: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var displayName: String
    public var receivingPaused: Bool

    public init(
        schemaVersion: Int = 1,
        displayName: String = PreferencesStore.defaultDisplayName(),
        receivingPaused: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.displayName = displayName
        self.receivingPaused = receivingPaused
    }
}

public actor PreferencesStore {
    private let fileURL: URL?
    private var current: AppPreferences

    public init(fileURL: URL? = nil, defaults: AppPreferences = AppPreferences()) throws {
        self.fileURL = fileURL
        if let fileURL, let loaded = try AtomicJSONFile.read(AppPreferences.self, from: fileURL) {
            self.current = loaded
        } else {
            self.current = defaults
        }
    }

    public static func defaultDisplayName() -> String {
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { return "Mac" }
        return String(name.prefix(48))
    }

    public static func persistent(directory: URL = AppPaths.dataDirectory()) throws -> PreferencesStore {
        try PreferencesStore(fileURL: directory.appendingPathComponent("preferences.json"))
    }

    public static func inMemory(displayName: String = "Test Mac") -> PreferencesStore {
        try! PreferencesStore(fileURL: nil, defaults: AppPreferences(displayName: displayName))
    }

    public func preferences() -> AppPreferences {
        current
    }

    public func update(_ transform: @Sendable (inout AppPreferences) -> Void) throws {
        transform(&current)
        if let fileURL {
            try AtomicJSONFile.write(current, to: fileURL, posixPermissions: 0o600)
        }
    }
}
