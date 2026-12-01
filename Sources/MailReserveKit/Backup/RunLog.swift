// RunLog.swift — a plain-text log of one backup run, written to <archive>/logs/<timestamp>.log so it
// sits next to the mail it describes. Logs never contain message bodies, subjects or passwords.

import Foundation

public final class RunLog {
    public let fileURL: URL?
    public private(set) var lines: [String] = []
    private let handle: FileHandle?
    private let timestamp: DateFormatter

    /// A log that also writes to `directory/<start time>.log`. Pass nil to keep it in memory only.
    public init(directory: URL?, startedAt: Date = Date()) {
        timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.timeZone = TimeZone(identifier: "UTC")
        timestamp.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"

        guard let directory else {
            fileURL = nil
            handle = nil
            return
        }
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.timeZone = TimeZone(identifier: "UTC")
        name.dateFormat = "yyyy-MM-dd_HHmmss"
        let url = directory.appendingPathComponent("\(name.string(from: startedAt)).log")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fileURL = url
        handle = try? FileHandle(forWritingTo: url)
    }

    deinit {
        try? handle?.close()
    }

    public func write(_ message: String, at date: Date = Date()) {
        let line = "\(timestamp.string(from: date)) \(message)"
        lines.append(line)
        try? handle?.write(contentsOf: Data((line + "\n").utf8))
    }
}
