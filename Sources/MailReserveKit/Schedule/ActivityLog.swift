// ActivityLog.swift — a small running log of what the app's scheduler did: backups skipped because
// the backup folder wasn't available, Keychain refusals, the schedule being switched on or off.
// It lives in MailReserve's support folder (activity.log), not in the archive, because the archive
// is exactly what is missing when a backup is skipped. Each backup's own details stay in the
// archive's logs/ folder (RunLog).
//
// One line per event, oldest first. When the file passes `maxBytes` it is renamed to activity.log.1
// (replacing the previous one), so it never grows without bound. Never contains passwords, subjects
// or message bodies.

import Foundation

public final class ActivityLog: @unchecked Sendable {
    // @unchecked: every file access goes through `lock`.
    public let fileURL: URL
    let maxBytes: Int
    private let lock = NSLock()
    private let timestamp: DateFormatter

    public init(fileURL: URL, maxBytes: Int = 1_000_000) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
        timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.timeZone = TimeZone(identifier: "UTC")
        timestamp.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    }

    /// ~/Library/Application Support/MailReserve/activity.log on macOS.
    public static func defaultLog() throws -> ActivityLog {
        ActivityLog(fileURL: try SupportDirectory.url().appendingPathComponent("activity.log"))
    }

    /// The rotated-out older file.
    public var previousFileURL: URL { fileURL.appendingPathExtension("1") }

    /// Appends one line. Logging must never stop a backup, so failures are ignored.
    public func write(_ message: String, at date: Date = Date()) {
        let line = Data("\(lock.withLock { timestamp.string(from: date) }) \(message)\n".utf8)
        lock.withLock {
            let manager = FileManager.default
            try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? manager.attributesOfItem(atPath: fileURL.path))?[.size] as? Int, size + line.count > maxBytes {
                try? manager.removeItem(at: previousFileURL)
                try? manager.moveItem(at: fileURL, to: previousFileURL)
            }
            if !manager.fileExists(atPath: fileURL.path) {
                manager.createFile(atPath: fileURL.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    /// The last `count` lines of the current file, oldest first (for the app's History view).
    public func recentLines(_ count: Int) -> [String] {
        lock.withLock {
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
            return Array(text.split(separator: "\n").suffix(count).map(String.init))
        }
    }
}
