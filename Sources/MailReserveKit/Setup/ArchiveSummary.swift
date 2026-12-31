// ArchiveSummary.swift — what the archive holds, for the app's Summary tab: emails and storage per
// account and folder, emails per year, mail deleted on the server but kept here, free space, and
// whether each folder has as many messages as the server showed at the last backup. Folders that were
// deleted on the server are still listed, marked as gone.
//
// Everything comes from the local index. The archive itself is never walked: on a NAS with hundreds
// of thousands of files that takes minutes. So sizes are the emails' own sizes; the disk may use a
// little more, because it stores files in whole blocks.

import Foundation

public struct ArchiveSummary: Equatable, Sendable {
    public struct Year: Equatable, Sendable, Identifiable {
        public var year: Int
        public var messages: Int
        public var bytes: Int64
        public var id: Int { year }
    }

    public var accounts: [AccountSummary]
    /// Emails by the year the server received them (UTC), oldest first. Years without mail are included.
    public var years: [Year]
    public var lastRun: RunRecord?
    /// Free space where the backup folder is, if the system can tell.
    public var freeBytes: Int64?

    public var messages: Int { accounts.reduce(0) { $0 + $1.messages } }
    public var bytes: Int64 { accounts.reduce(0) { $0 + $1.bytes } }
    public var deletedOnServer: Int { accounts.reduce(0) { $0 + $1.deletedOnServer } }
}

public struct AccountSummary: Equatable, Sendable, Identifiable {
    public var id: String
    /// False for an account that was removed from MailReserve; its mail stays in the archive.
    public var isBackedUp: Bool
    /// Each email counts once, however many folders it's in.
    public var messages: Int
    public var bytes: Int64
    public var oldest: Date?
    public var newest: Date?
    /// Emails that are gone from the server and exist only in the archive (as far as MailReserve knows).
    public var deletedOnServer: Int
    /// Most emails first.
    public var folders: [FolderSummary]

    /// All folders together: the most serious result wins, so one incomplete folder is never hidden.
    public var serverCheck: ServerCheck {
        let checks = folders.map(\.serverCheck)
        let missing = checks.reduce(0) { if case .missing(let count) = $1 { return $0 + count } else { return $0 } }
        if missing > 0 { return .missing(missing) }
        if checks.contains(.serverMayHideMail) { return .serverMayHideMail }
        let extra = checks.reduce(0) { if case .moreThanServer(let count) = $1 { return $0 + count } else { return $0 } }
        if extra > 0 { return .moreThanServer(extra) }
        // An unchecked folder that holds mail means "matches" can't be claimed for the account.
        if folders.contains(where: { $0.serverCheck == .notChecked && $0.messages > 0 }) { return .notChecked }
        if checks.contains(.matches) { return .matches }
        return checks.contains(.notOnServer) ? .notOnServer : .notChecked
    }

    /// Folders that were deleted (or renamed) on the server; their mail is still here.
    public var missingFolders: Int { folders.filter { $0.serverCheck == .notOnServer }.count }
}

public struct FolderSummary: Equatable, Sendable, Identifiable {
    public var name: String
    /// Everything backed up from this folder, including mail deleted on the server since. An email in
    /// two folders counts in both, as it does on the server.
    public var messages: Int
    /// How many of `messages` were deleted from this folder on the server and are in no other.
    public var deletedOnServer = 0
    /// How many the server showed at the last check, and when that was.
    public var serverCount: Int?
    public var serverCheckedAt: Date?
    /// When a backup first found the folder gone from the server.
    public var missingSince: Date?
    public var serverCheck: ServerCheck
    public var id: String { name }
}

/// How a folder in the archive compares with the server's own message count at the last backup.
public enum ServerCheck: Equatable, Sendable {
    /// No backup has checked it yet, or it's no longer backed up.
    case notChecked
    case matches
    /// The server showed this many more than are backed up.
    case missing(Int)
    /// The server showed this many fewer (deleted there while a backup was interrupted, say).
    case moreThanServer(Int)
    /// Yahoo showed exactly 10,000, its regular server's limit, so there may be more mail.
    case serverMayHideMail
    /// The folder was deleted or renamed on the server.
    case notOnServer

    static func compare(messages: Int, serverCount: Int?, provider: Provider?) -> ServerCheck {
        guard let serverCount else { return .notChecked }
        if messages < serverCount { return .missing(serverCount - messages) }
        if provider == .yahoo && serverCount == SyncEngine.yahooFolderCap { return .serverMayHideMail }
        return messages == serverCount ? .matches : .moreThanServer(messages - serverCount)
    }
}

extension ArchiveSummary {
    public enum Result: Equatable, Sendable {
        case noDestination
        /// See `RunHistory.Result.destinationUnavailable`.
        case destinationUnavailable
        case noBackups
        case summary(ArchiveSummary)
    }

    public static func load(config: AppConfig, supportDirectory: URL) throws -> Result {
        guard let destination = config.destination else { return .noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return .destinationUnavailable }
        guard let marker = try ArchiveMarker.open(at: root) else { return .noBackups }
        let indexURL = marker.indexURL(supportDirectory: supportDirectory)
        // Don't create an empty index just to read it.
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return .noBackups }

        let totals = try IndexStore(url: indexURL).totals()
        guard totals.lastRun != nil else { return .noBackups }
        return .summary(ArchiveSummary(totals: totals, config: config, freeBytes: freeSpace(at: root)))
    }

    init(totals: IndexTotals, config: AppConfig, freeBytes: Int64?) {
        let stored = Dictionary(uniqueKeysWithValues: totals.accounts.map { ($0.accountID, $0) })
        let folders = Dictionary(grouping: totals.folders, by: \.accountID)
        let configured = Dictionary(uniqueKeysWithValues: config.accounts.map { ($0.id, $0) })
        // Accounts in Settings (even with nothing saved yet), plus removed ones whose mail is still here.
        accounts = Set(configured.keys).union(stored.keys).map { id in
            let account = stored[id]
            return AccountSummary(
                id: id, isBackedUp: configured[id] != nil,
                messages: account?.messages ?? 0, bytes: account?.bytes ?? 0,
                oldest: account?.oldest, newest: account?.newest, deletedOnServer: account?.deletedOnServer ?? 0,
                folders: (folders[id] ?? []).compactMap { folder in
                    // Gone, and nothing was ever backed up from it: nothing to show.
                    if folder.missingSince != nil && folder.messages + folder.kept == 0 { return nil }
                    return FolderSummary(
                        name: folder.name, messages: folder.messages + folder.kept, deletedOnServer: folder.kept,
                        serverCount: folder.serverCount, serverCheckedAt: folder.serverCheckedAt, missingSince: folder.missingSince,
                        serverCheck: folder.missingSince != nil ? .notOnServer : .compare(messages: folder.messages, serverCount: folder.serverCount, provider: configured[id]?.provider)
                    )
                }
                .sorted { ($1.messages, $0.name) < ($0.messages, $1.name) }
            )
        }
        .sorted { ($1.messages, $0.id) < ($0.messages, $1.id) }

        let byYear = Dictionary(uniqueKeysWithValues: totals.years.map { ($0.year, $0) })
        if let first = byYear.keys.min(), let last = byYear.keys.max() {
            years = (first...last).map { Year(year: $0, messages: byYear[$0]?.messages ?? 0, bytes: byYear[$0]?.bytes ?? 0) }
        } else {
            years = []
        }
        lastRun = totals.lastRun
        self.freeBytes = freeBytes
    }

    private static func freeSpace(at root: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: root.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }
}
