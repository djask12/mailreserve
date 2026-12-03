// DestinationSetup.swift — getting a folder ready to hold the archive. Shared by
// `mailreserve destination set` and the app's Destination settings.

import Foundation

public enum DestinationSetupError: Error, Equatable, CustomStringConvertible {
    /// The folder's parent doesn't exist. Usually a typo, so nothing is created.
    case parentMissing(String)
    case unavailable(DestinationStatus)

    public var description: String {
        switch self {
        case .parentMissing(let path): return "\(path) doesn't exist. Check the path."
        case .unavailable(let status): return status.message
        }
    }
}

public enum DestinationSetup {
    /// Makes `folder` ready as the archive: creates it if only its last part is missing, checks it is
    /// writable, and marks it as an archive (keeping the ID if it already is one).
    public static func prepare(_ folder: URL) throws -> ArchiveMarker {
        var status = DestinationCheck.check(folder)
        if case .missing(let unmounted) = status, !unmounted {
            // Create just the last folder; a missing parent usually means a typo.
            let parent = folder.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: parent.path) else {
                throw DestinationSetupError.parentMissing(parent.path)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            status = DestinationCheck.check(folder)
        }
        guard status.isReady else { throw DestinationSetupError.unavailable(status) }
        return try ArchiveMarker.openOrCreate(at: folder)
    }
}
