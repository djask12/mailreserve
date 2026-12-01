// DestinationCheck.swift — makes sure the archive folder is really there and writable before a run
// starts. On a NAS this is what stops a backup from quietly filling the Mac's own disk when the
// share isn't mounted.

import Foundation

public enum DestinationStatus: Equatable, Sendable {
    case ready
    /// The folder doesn't exist. For a path under /Volumes this usually means the drive or NAS
    /// share isn't mounted.
    case missing(volumeLikelyUnmounted: Bool)
    case notADirectory
    case notWritable

    public var isReady: Bool { self == .ready }

    public var message: String {
        switch self {
        case .ready:
            return "Ready."
        case .missing(let unmounted):
            return unmounted
                ? "The backup folder isn't available. Is the drive or NAS share mounted?"
                : "The backup folder doesn't exist."
        case .notADirectory:
            return "The backup destination is a file, not a folder."
        case .notWritable:
            return "MailReserve can't write to the backup folder. Check its permissions."
        }
    }
}

public enum DestinationCheck {
    public static func check(_ root: URL) -> DestinationStatus {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            return .missing(volumeLikelyUnmounted: isOnUnmountedVolume(root))
        }
        guard isDirectory.boolValue else { return .notADirectory }

        // Prove writability with a real write: permission bits on network shares can't be trusted.
        let probe = root.appendingPathComponent(".mailreserve-write-test-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data("ok".utf8)) else {
            return .notWritable
        }
        try? FileManager.default.removeItem(at: probe)
        return .ready
    }

    /// True for "/Volumes/<name>/..." when "/Volumes/<name>" itself is missing.
    static func isOnUnmountedVolume(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents  // ["/", "Volumes", "<name>", ...]
        guard components.count >= 3, components[1] == "Volumes" else { return false }
        let volume = "/Volumes/" + components[2]
        return !FileManager.default.fileExists(atPath: volume)
    }
}
