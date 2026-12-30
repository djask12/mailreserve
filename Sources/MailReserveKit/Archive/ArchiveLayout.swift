// ArchiveLayout.swift — where each message lives inside the archive folder:
//
//   <root>/<email>/<folder path...>/<YYYY>/<MM>/<YYYY-MM-DD>_<subject-slug>_<id8>.eml
//
// Gmail's folder path is always "All Mail" (labels go in the index). Dates are the server's
// INTERNALDATE in UTC, so a name never changes when the Mac's time zone does. Names are
// deterministic: the same message always maps to the same path, which lets an interrupted run
// recognise a file it already wrote.

import Foundation

public struct ArchiveLayout: Sendable {
    public static let gmailFolderPath = ["All Mail"]

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func accountDirectory(email: String) -> URL {
        root.appendingPathComponent(FileNameSanitizer.pathComponent(email.lowercased()), isDirectory: true)
    }

    /// Where message bodies are written while they download, before moving to their final place.
    public func stagingDirectory(email: String) -> URL {
        accountDirectory(email: email).appendingPathComponent(".staging", isDirectory: true)
    }

    /// `folderPath` is the IMAP folder split on its delimiter, e.g. ["2025 Mail", "Q1"].
    public func folderDirectory(email: String, folderPath: [String]) -> URL {
        folderPath.reduce(accountDirectory(email: email)) {
            $0.appendingPathComponent(FileNameSanitizer.pathComponent($1), isDirectory: true)
        }
    }

    public func messageURL(
        email: String, folderPath: [String], internalDate: Date, subject: String?, identity: MessageIdentity
    ) -> URL {
        let parts = Self.utcCalendar.dateComponents([.year, .month, .day], from: internalDate)
        let year = String(format: "%04d", parts.year ?? 0)
        let month = String(format: "%02d", parts.month ?? 0)
        let day = String(format: "%02d", parts.day ?? 0)
        let name = "\(year)-\(month)-\(day)_\(FileNameSanitizer.slug(subject))_\(identity.shortHash).eml"
        return folderDirectory(email: email, folderPath: folderPath)
            .appendingPathComponent(year, isDirectory: true)
            .appendingPathComponent(month, isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }

    /// Path relative to the archive root, as stored in the index (so the archive can move).
    public func relativePath(of url: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return path }
        return String(path.dropFirst(rootPath.count + 1))
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}
