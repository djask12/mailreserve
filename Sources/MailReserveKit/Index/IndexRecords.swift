// IndexRecords.swift — Swift types for rows in the index tables (see Schema.swift).

import Foundation
import GRDB

/// A folder and how far it has been synced.
public struct FolderState: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "folder"

    public var id: Int64?
    public var accountID: String
    public var name: String
    public var role: String?
    public var uidValidity: Int64?
    /// Highest UID whose message is safely in the archive and index. Incremental runs fetch above it.
    public var highestUID: Int64
    public var lastSyncedAt: Date?
    /// The folder's HIGHESTMODSEQ when labels were last refreshed (CONDSTORE servers only).
    public var highestModSeq: Int64?
    /// How many messages the server showed here when a backup last opened the folder, and when.
    public var serverCount: Int?
    public var serverCheckedAt: Date?
    /// When a backup first found the folder gone from the server (deleted or renamed). Its messages stay
    /// linked to it. Nil while the folder is there.
    public var missingSince: Date?

    public init(accountID: String, name: String, role: String? = nil, uidValidity: Int64? = nil, highestUID: Int64 = 0) {
        self.accountID = accountID
        self.name = name
        self.role = role
        self.uidValidity = uidValidity
        self.highestUID = highestUID
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A message stored in the archive.
public struct MessageRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "message"

    public var id: Int64?
    public var accountID: String
    /// `MessageIdentity.key`.
    public var identity: String
    /// Path relative to the archive root.
    public var path: String
    public var internalDate: Date
    public var size: Int64
    public var subject: String?
    public var sender: String?
    public var deletedOnServer: Bool
    public var addedAt: Date
    /// The folder this message was last removed from on the server, if any.
    public var lastFolderID: Int64?

    public init(
        accountID: String, identity: MessageIdentity, path: String, internalDate: Date, size: Int64,
        subject: String? = nil, sender: String? = nil, addedAt: Date = Date()
    ) {
        self.accountID = accountID
        self.identity = identity.key
        self.path = path
        self.internalDate = internalDate
        self.size = size
        self.subject = subject
        self.sender = sender
        self.deletedOnServer = false
        self.addedAt = addedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public enum RunStatus: String, Codable, Sendable {
    case running
    case succeeded
    /// Finished, but some messages or folders failed (see runError).
    case completedWithErrors
    /// The provider kept throttling ("try again later"); the next run continues.
    case pausedByProvider
    case failed
    /// Stopped by the user (the app's Stop button); the next run continues where it stopped.
    case stopped
}

public struct RunRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "run"

    public var id: Int64?
    public var startedAt: Date
    public var finishedAt: Date?
    public var status: RunStatus
    public var messagesAdded: Int

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct RunErrorRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "runError"

    public var id: Int64?
    public var runID: Int64
    public var accountID: String?
    public var folder: String?
    /// Plain-language description. Never contains message bodies or passwords.
    public var message: String
    public var occurredAt: Date

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Totals over the whole index, as `IndexStore.totals()` reads them. `ArchiveSummary` arranges them.
struct IndexTotals {
    struct Account: Decodable, FetchableRecord {
        var accountID: String
        var messages: Int
        var bytes: Int64
        var oldest: Date
        var newest: Date
        var deletedOnServer: Int
    }

    struct Folder: Decodable, FetchableRecord {
        var accountID: String
        var name: String
        /// Emails in the folder on the server (or when the folder was last seen, if it's gone).
        var messages: Int
        /// Emails deleted on the server that were last in this folder.
        var kept: Int
        var serverCount: Int?
        var serverCheckedAt: Date?
        var missingSince: Date?
    }

    struct Year: Decodable, FetchableRecord {
        var year: Int
        var messages: Int
        var bytes: Int64
    }

    var accounts: [Account]
    var folders: [Folder]
    var years: [Year]
    var lastRun: RunRecord?
}
