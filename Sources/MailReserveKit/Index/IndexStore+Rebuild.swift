// IndexStore+Rebuild.swift — what rebuilding the index from the .eml files needs (see IndexRebuilder),
// and how the next backup fills in what the files couldn't tell: Gmail IDs, exact times, folder names.

import Foundation
import GRDB

/// A message as read from its file.
struct RebuiltMessage: Sendable {
    var file: ArchivedFile
    var accountID: String
    /// Only used if the account isn't in the index yet.
    var provider: Provider
    var identity: MessageIdentity
    var size: Int64
    var subject: String?
    var sender: String?
}

extension IndexStore {
    // MARK: Rebuilding

    func close() throws { try database.close() }

    /// The file of every message in the index.
    func paths() throws -> Set<String> {
        try database.read { db in try String.fetchSet(db, sql: "SELECT path FROM message") }
    }

    func removeMessages(paths: Set<String>) throws {
        try database.write { db in
            for path in paths { try db.execute(sql: "DELETE FROM message WHERE path = ?", arguments: [path]) }
        }
    }

    /// Adds messages read from their files, in one transaction. Returns how many were skipped because the
    /// account already has the same message in another file.
    func addRebuilt(_ messages: [RebuiltMessage], now: Date) throws -> Int {
        try database.write { db in
            var skipped = 0
            for message in messages {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO account (id, provider, createdAt) VALUES (?, ?, ?)",
                    arguments: [message.accountID, message.provider.rawValue, now]
                )
                let folder = try Self.folderID(db, accountID: message.accountID, name: message.file.folderPath.joined(separator: "/"))
                if try MessageRecord.filter(Column("accountID") == message.accountID && Column("identity") == message.identity.key).fetchCount(db) > 0 {
                    skipped += 1
                    continue
                }
                var record = MessageRecord(
                    accountID: message.accountID, identity: message.identity, path: message.file.path,
                    internalDate: message.file.day, size: message.size, subject: message.subject, sender: message.sender,
                    addedAt: message.file.modifiedAt ?? now
                )
                // Not a link: links need the server's UID. If the next backup doesn't find the message in
                // any folder, this is where it's listed as deleted from.
                record.lastFolderID = folder
                try record.insert(db)
            }
            return skipped
        }
    }

    /// Copies the list of past backups and their errors from the old index.
    func copyRuns(from old: IndexStore) throws {
        let (runs, errors) = try old.database.read { db in (try RunRecord.fetchAll(db), try RunErrorRecord.fetchAll(db)) }
        try database.write { db in
            try db.execute(sql: "DELETE FROM runError; DELETE FROM run")
            for var run in runs { try run.insert(db) }
            for var error in errors { try error.insert(db) }
        }
    }

    /// Copies what the files don't contain from the old index, for every message both have in the same
    /// file: Gmail's ID, the exact time, labels, the folder it was last in and whether it was deleted on the
    /// server. For mail that's gone from the server, no backup could ever bring these back.
    ///
    /// UIDs are left out on purpose. Without them the next backup goes through every folder again, and so
    /// finds anything a faulty old index had missed.
    func copyDetails(from old: IndexStore) throws {
        try old.database.read { oldDB in
            try database.write { db in
                // Looked up here and not by SQLite, because Swift sees "é" and "e" + accent as the same.
                var ids: [String: Int64] = [:]
                let rows = try Row.fetchCursor(db, sql: "SELECT path, id FROM message")
                while let row = try rows.next() { ids[row["path"]] = row["id"] }
                let labels = try oldDB.cachedStatement(sql: "SELECT label FROM messageLabel WHERE messageID = ?")
                // The folder it's in, or else the one it was last removed from.
                let folderName = try oldDB.cachedStatement(sql: """
                    SELECT name FROM folder WHERE id = IFNULL(
                        (SELECT folderID FROM messageFolder WHERE messageID = ? ORDER BY folderID LIMIT 1), ?)
                    """)
                var folderIDs: [String: Int64] = [:]
                let messages = try MessageRecord.fetchCursor(oldDB)
                while let message = try messages.next() {
                    guard let id = ids[message.path],
                          // Only if it's the identity that the file was named after.
                          let identity = MessageIdentity(key: message.identity),
                          identity.shortHash == ArchivedFile(relativePath: message.path)?.shortHash else { continue }
                    var folderID: Int64?
                    if let name = try String.fetchOne(folderName, arguments: [message.id, message.lastFolderID]) {
                        let key = "\(message.accountID)/\(name)"
                        folderID = try folderIDs[key] ?? Self.folderID(db, accountID: message.accountID, name: name)
                        folderIDs[key] = folderID
                    }
                    try db.execute(
                        sql: """
                            UPDATE OR IGNORE message SET identity = ?, internalDate = ?, deletedOnServer = ?, addedAt = ?,
                                lastFolderID = IFNULL(?, lastFolderID) WHERE id = ?
                            """,
                        arguments: [message.identity, message.internalDate, message.deletedOnServer, message.addedAt, folderID, id]
                    )
                    try Self.replaceLabels(db, messageID: id, labels: String.fetchAll(labels, arguments: [message.id]))
                }
            }
        }
    }

    /// The folder's row, added if needed.
    private static func folderID(_ db: Database, accountID: String, name: String) throws -> Int64? {
        var folder = try FolderState.filter(Column("accountID") == accountID && Column("name") == name).fetchOne(db)
            ?? FolderState(accountID: accountID, name: name)
        if folder.id == nil { try folder.insert(db) }
        return folder.id
    }

    // MARK: Filling in the rest at the next backup

    /// The archived message that a message on the server is a copy of, if any. Also completes what a
    /// rebuilt index had to guess: the identity of Gmail messages, and the time of day.
    func archivedMessage(accountID: String, identity: MessageIdentity, internalDate: Date, size: Int) throws -> Int64? {
        if let known = try message(accountID: accountID, identity: identity), let id = known.id {
            // Same day only: a copy in another folder can have another date, and the file's name has the first.
            if ArchivedFile.isNoon(known.internalDate), known.internalDate != internalDate,
               ArchivedFile.isSameDay(known.internalDate, internalDate) {
                try database.write { db in
                    try db.execute(sql: "UPDATE message SET internalDate = ? WHERE id = ?", arguments: [internalDate, id])
                }
            }
            return id
        }
        return try database.write { db in
            // All recovered messages with this short hash (";" follows ":" in ASCII). Normally none or one.
            let prefix = "recovered:\(identity.shortHash)"
            let candidates = try MessageRecord
                .filter(Column("accountID") == accountID && Column("identity") >= prefix + ":" && Column("identity") < prefix + ";")
                .order(Column("identity")).fetchAll(db)
            guard var match = candidates.first(where: {
                $0.size == Int64(size) && ArchivedFile.isSameDay($0.internalDate, internalDate)
            }) else { return nil }
            match.identity = identity.key
            match.internalDate = internalDate
            try match.update(db)
            return match.id
        }
    }

    /// Gives folders made from archive paths their real names. `names` maps a cleaned-up path
    /// ("Work/2025") to the server's folder name; capitals don't matter, as on most disks.
    func nameRebuiltFolders(accountID: String, names: [String: String]) throws {
        try database.write { db in
            // Folders that were never synced. A backup sets the UIDVALIDITY as soon as it opens a folder.
            let rebuilt = try FolderState
                .filter(Column("accountID") == accountID && Column("uidValidity") == nil && Column("lastSyncedAt") == nil).fetchAll(db)
            for var folder in rebuilt {
                guard let name = names[folder.name.lowercased()], name != folder.name else { continue }
                if let named = try FolderState.filter(Column("accountID") == accountID && Column("name") == name).fetchOne(db) {
                    // The old index already supplied the real name: one folder, not two.
                    try db.execute(sql: "UPDATE message SET lastFolderID = ? WHERE lastFolderID = ?", arguments: [named.id, folder.id])
                    try folder.delete(db)
                } else {
                    folder.name = name
                    try folder.update(db)
                }
            }
        }
    }
}
