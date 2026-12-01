// ArchiveMarker.swift — the small "mailreserve-archive.json" at the root of every archive. It gives
// the archive a permanent ID, so MailReserve can find its local index again (indexes live on the Mac,
// not on the NAS) and recognise the archive after a move or on a new Mac.

import Foundation

public struct ArchiveMarker: Codable, Equatable, Sendable {
    public static let fileName = "mailreserve-archive.json"
    public static let currentFormat = 1

    public var format: Int
    public var archiveID: UUID
    public var createdAt: Date

    public enum MarkerError: Error, Equatable, CustomStringConvertible {
        case newerFormat(Int)
        public var description: String {
            switch self {
            case .newerFormat(let format):
                return "This archive was created by a newer MailReserve (format \(format)). Update MailReserve."
            }
        }
    }

    /// Reads the marker at `root`, or nil when the folder isn't an archive yet. Never writes.
    public static func open(at root: URL) throws -> ArchiveMarker? {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(fileName).path) else { return nil }
        return try openOrCreate(at: root)
    }

    /// Reads the marker at `root`, or creates one if the folder has none yet.
    public static func openOrCreate(at root: URL, now: Date = Date()) throws -> ArchiveMarker {
        let url = root.appendingPathComponent(fileName)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if FileManager.default.fileExists(atPath: url.path) {
            let marker = try decoder.decode(ArchiveMarker.self, from: Data(contentsOf: url))
            guard marker.format <= currentFormat else { throw MarkerError.newerFormat(marker.format) }
            return marker
        }
        let marker = ArchiveMarker(format: currentFormat, archiveID: UUID(), createdAt: now)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(marker).write(to: url, options: .atomic)
        return marker
    }

    /// Where this archive's search index lives on this Mac. SQLite isn't safe on network shares,
    /// so the index stays local and can always be rebuilt from the .eml files.
    public func indexURL(supportDirectory: URL) -> URL {
        supportDirectory
            .appendingPathComponent("archives", isDirectory: true)
            .appendingPathComponent(archiveID.uuidString, isDirectory: true)
            .appendingPathComponent("index.sqlite")
    }
}
