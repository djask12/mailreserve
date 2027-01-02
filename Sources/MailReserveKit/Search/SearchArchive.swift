// SearchArchive.swift — finds an archive's index and search index on this Mac. Shared by
// `mailreserve search`, `mailreserve index` and the app.

import Foundation

public struct SearchArchive: Sendable {
    public let root: URL
    public let index: IndexStore
    public let store: SearchStore

    public enum Result: Sendable {
        case noDestination
        /// See `RunHistory.Result.destinationUnavailable`.
        case destinationUnavailable
        case noBackups
        case ready(SearchArchive)
    }

    public static func open(config: AppConfig, supportDirectory: URL) throws -> Result {
        guard let destination = config.destination else { return .noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return .destinationUnavailable }
        guard let marker = try ArchiveMarker.open(at: root) else { return .noBackups }
        let indexURL = marker.indexURL(supportDirectory: supportDirectory)
        // Don't create an empty index just to read it.
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return .noBackups }
        let index = try IndexStore(url: indexURL)
        return .ready(SearchArchive(
            root: root, index: index,
            store: try SearchStore(url: searchURL(nextTo: indexURL), indexURL: indexURL, index: index)
        ))
    }

    static func searchURL(nextTo indexURL: URL) -> URL {
        indexURL.deletingLastPathComponent().appendingPathComponent("search.sqlite")
    }

    public func progress() throws -> SearchProgress {
        SearchProgress(indexed: try store.indexedCount(), total: try index.messageCount())
    }
}

/// How much of the archive can be searched so far.
public struct SearchProgress: Equatable, Sendable {
    public var indexed: Int
    public var total: Int

    public init(indexed: Int, total: Int) {
        self.indexed = indexed
        self.total = total
    }
}
