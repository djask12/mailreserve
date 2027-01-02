// SearchArchive.swift — finds an archive's index and search index on this Mac. Shared by
// `mailreserve search`, `mailreserve index` and the app.

import Foundation
import GRDB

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

    /// `emptyingSearch` throws away the search index first, even one too damaged to open.
    public static func open(config: AppConfig, supportDirectory: URL, emptyingSearch: Bool = false) throws -> Result {
        guard let destination = config.destination else { return .noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return .destinationUnavailable }
        guard let marker = try ArchiveMarker.open(at: root) else { return .noBackups }
        let indexURL = marker.indexURL(supportDirectory: supportDirectory)
        // Don't create an empty index just to read it.
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return .noBackups }
        let index = try IndexStore(url: indexURL)
        let searchURL = searchURL(nextTo: indexURL)
        func openStore() throws -> SearchStore { try SearchStore(url: searchURL, indexURL: indexURL, index: index) }
        guard emptyingSearch else { return .ready(SearchArchive(root: root, index: index, store: try openStore())) }
        do {
            // Emptied rather than deleted, because the app may have it open.
            let store = try openStore()
            try store.removeAll()
            return .ready(SearchArchive(root: root, index: index, store: store))
        } catch let error as DatabaseError where [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: searchURL.path + suffix) }
            return .ready(SearchArchive(root: root, index: index, store: try openStore()))
        }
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
