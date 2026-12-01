// ConfigStore.swift — reads and writes config.json. Writes are atomic, so a crash never leaves a
// half-written config behind.

import Foundation

public struct ConfigStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// ~/Library/Application Support/MailReserve/config.json on macOS.
    public static func defaultStore() throws -> ConfigStore {
        ConfigStore(fileURL: try SupportDirectory.url().appendingPathComponent("config.json"))
    }

    /// Returns an empty config when the file doesn't exist yet (first run).
    public func load() throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return AppConfig() }
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: fileURL))
        guard config.version <= AppConfig.currentVersion else {
            throw ConfigError.unsupportedVersion(config.version)
        }
        return config
    }

    public func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }
}

/// MailReserve's private folder on this Mac: config and the local search indexes.
public enum SupportDirectory {
    public static func url() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("MailReserve", isDirectory: true)
    }
}
