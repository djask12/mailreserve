// IndexStore.swift — the local SQLite index (via GRDB). Lives on the Mac, never on the NAS
// (see ArchiveMarker.indexURL). All writes are transactions, so the index is never half-updated.

import Foundation
import GRDB

public final class IndexStore: Sendable {
    private let database: DatabaseQueue

    /// Opens (or creates) the index at `url` and brings its schema up to date.
    public convenience init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The app reads the index (Summary, History) while a backup, maybe the CLI's, writes to it.
        // SQLite's default is to fail at once when the other side holds the file; wait instead, so
        // looking at a summary can never make a backup fail.
        var configuration = Configuration()
        configuration.busyMode = .timeout(30)
        try self.init(database: DatabaseQueue(path: url.path, configuration: configuration))
    }

    /// A throwaway in-memory index, for tests.
    public static func inMemory() throws -> IndexStore {
        try IndexStore(database: DatabaseQueue())
    }

    private init(database: DatabaseQueue) throws {
        self.database = database
        try Schema.migrator.migrate(database)
    }

    // MARK: Accounts

    /// Adds the account row if it isn't there yet.
    public func ensureAccount(_ accountID: String, provider: Provider, now: Date = Date()) throws {
        try database.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO account (id, provider, createdAt) VALUES (?, ?, ?)",
                arguments: [accountID, provider.rawValue, now]
            )
        }
    }

    // MARK: Folders

    public func folder(accountID: String, name: String) throws -> FolderState? {
        try database.read { db in
            try FolderState.filter(Column("accountID") == accountID && Column("name") == name).fetchOne(db)
        }
    }

    /// Inserts a new folder or updates an existing one; returns it with its `id` set.
    @discardableResult
    public func saveFolder(_ folder: FolderState) throws -> FolderState {
        try database.write { db in
            var folder = folder
            try folder.save(db)
            return folder
        }
    }

    /// Forgets the server's message counts of folders not in `names`: no longer backed up, or gone from
    /// the server. An old count would otherwise look like a fresh check forever.
    public func clearServerCounts(accountID: String, except names: [String]) throws {
        try database.write { db in
            try FolderState.filter(Column("accountID") == accountID && !names.contains(Column("name")))
                .updateAll(db, Column("serverCount").set(to: nil), Column("serverCheckedAt").set(to: nil))
        }
    }

    /// Compares the account's known folders with `names`, every folder now on the server. Folders that
    /// are gone are marked and keep their messages; folders that are back are unmarked. Returns the
    /// names of newly missing folders that hold mail.
    public func updateMissingFolders(accountID: String, onServer names: [String], now: Date = Date()) throws -> [String] {
        try database.write { db in
            let account = FolderState.filter(Column("accountID") == accountID)
            let back = try account.filter(Column("missingSince") != nil && names.contains(Column("name"))).fetchAll(db)
            for var folder in back {
                folder.missingSince = nil
                try folder.update(db)
                // Its mail is on the server again. Whatever isn't gets unlinked, and flagged, by this sync.
                try db.execute(
                    sql: "UPDATE message SET deletedOnServer = 0 WHERE deletedOnServer = 1 AND id IN (SELECT messageID FROM messageFolder WHERE folderID = ?)",
                    arguments: [folder.id]
                )
            }
            var newlyMissing: [String] = []
            for var folder in try account.filter(Column("missingSince") == nil && !names.contains(Column("name"))).order(Column("name")).fetchAll(db) {
                folder.missingSince = now
                try folder.update(db)
                let holdsMail = try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM messageFolder WHERE folderID = ?)", arguments: [folder.id]
                ) ?? false
                if holdsMail { newlyMissing.append(folder.name) }
            }
            return newlyMissing
        }
    }

    /// The server rebuilt the folder (UIDVALIDITY changed): its old UIDs mean nothing now. Forget
    /// them and start the folder over. Messages and files stay; re-found messages are matched by
    /// identity, so nothing is downloaded or stored twice.
    public func resetFolder(_ folderID: Int64, uidValidity: Int64) throws {
        try database.write { db in
            // Remembered, so mail that isn't found again still shows under this folder.
            try db.execute(
                sql: "UPDATE message SET lastFolderID = ? WHERE id IN (SELECT messageID FROM messageFolder WHERE folderID = ?)",
                arguments: [folderID, folderID]
            )
            try db.execute(sql: "DELETE FROM messageFolder WHERE folderID = ?", arguments: [folderID])
            try db.execute(
                sql: "UPDATE folder SET uidValidity = ?, highestUID = 0, highestModSeq = NULL WHERE id = ?",
                arguments: [uidValidity, folderID]
            )
        }
    }

    // MARK: Totals

    /// Everything the archive summary shows, read in one go so the numbers agree with each other.
    func totals() throws -> IndexTotals {
        try database.read { db in
            IndexTotals(
                accounts: try IndexTotals.Account.fetchAll(db, sql: """
                    SELECT accountID, COUNT(*) AS messages, SUM(size) AS bytes, MIN(internalDate) AS oldest,
                           MAX(internalDate) AS newest, SUM(deletedOnServer) AS deletedOnServer
                    FROM message GROUP BY accountID
                    """),
                folders: try IndexTotals.Folder.fetchAll(db, sql: """
                    SELECT accountID, name, serverCount, serverCheckedAt, missingSince,
                           (SELECT COUNT(*) FROM messageFolder WHERE folderID = folder.id) AS messages,
                           IFNULL(kept.count, 0) AS kept
                    FROM folder LEFT JOIN (
                        SELECT lastFolderID, COUNT(*) AS count FROM message
                        WHERE deletedOnServer = 1 AND lastFolderID IS NOT NULL
                          AND NOT EXISTS (SELECT 1 FROM messageFolder WHERE messageFolder.messageID = message.id)
                        GROUP BY lastFolderID
                    ) AS kept ON kept.lastFolderID = folder.id
                    """),
                years: try IndexTotals.Year.fetchAll(db, sql: """
                    SELECT CAST(strftime('%Y', internalDate) AS INTEGER) AS year, COUNT(*) AS messages, SUM(size) AS bytes
                    FROM message GROUP BY year ORDER BY year
                    """),
                lastRun: try RunRecord.order(Column("id").desc).fetchOne(db)
            )
        }
    }

    // MARK: Messages

    public func message(accountID: String, identity: MessageIdentity) throws -> MessageRecord? {
        try database.read { db in
            try MessageRecord.filter(Column("accountID") == accountID && Column("identity") == identity.key).fetchOne(db)
        }
    }

    /// Records a newly archived message, where it was found, and its labels, all in one transaction.
    @discardableResult
    public func addMessage(_ message: MessageRecord, folderID: Int64, uid: Int64, labels: [String] = []) throws -> MessageRecord {
        try database.write { db in
            var message = message
            try message.insert(db)
            guard let messageID = message.id else { preconditionFailure("insert did not set an id") }
            try Self.link(db, messageID: messageID, folderID: folderID, uid: uid)
            try Self.replaceLabels(db, messageID: messageID, labels: labels)
            return message
        }
    }

    /// Notes that an already-archived message also appears in `folderID` under `uid`.
    public func linkMessage(_ messageID: Int64, folderID: Int64, uid: Int64) throws {
        try database.write { db in try Self.link(db, messageID: messageID, folderID: folderID, uid: uid) }
    }

    public func setLabels(_ labels: [String], messageID: Int64) throws {
        try database.write { db in try Self.replaceLabels(db, messageID: messageID, labels: labels) }
    }

    /// Applies a label refresh for messages in `folderID`, in one transaction. UIDs the index doesn't
    /// know (not archived yet) are ignored. Returns how many messages' labels actually changed: a
    /// CHANGEDSINCE refresh also returns messages whose read/unread flag changed.
    @discardableResult
    public func updateLabels(_ updates: [LabelUpdate], folderID: Int64) throws -> Int {
        guard !updates.isEmpty else { return 0 }
        return try database.write { db in
            var changed = 0
            for update in updates {
                guard let messageID = try Int64.fetchOne(
                    db, sql: "SELECT messageID FROM messageFolder WHERE folderID = ? AND uid = ?",
                    arguments: [folderID, Int64(update.uid)]
                ) else { continue }
                let current = try String.fetchAll(db, sql: "SELECT label FROM messageLabel WHERE messageID = ?", arguments: [messageID])
                if Set(current) != Set(update.labels) {
                    try Self.replaceLabels(db, messageID: messageID, labels: update.labels)
                    changed += 1
                }
            }
            return changed
        }
    }

    public func labels(messageID: Int64) throws -> [String] {
        try database.read { db in
            try String.fetchAll(db, sql: "SELECT label FROM messageLabel WHERE messageID = ? ORDER BY label", arguments: [messageID])
        }
    }

    /// UIDs already recorded for a folder, ascending.
    public func uids(folderID: Int64) throws -> [Int64] {
        try database.read { db in
            try Int64.fetchAll(db, sql: "SELECT uid FROM messageFolder WHERE folderID = ? ORDER BY uid", arguments: [folderID])
        }
    }

    /// Flags messages that disappeared from the server. Their files are kept forever.
    public func markDeletedOnServer(messageIDs: [Int64]) throws {
        guard !messageIDs.isEmpty else { return }
        try database.write { db in
            _ = try MessageRecord.filter(keys: messageIDs).updateAll(db, Column("deletedOnServer").set(to: true))
        }
    }

    public func messageCount(accountID: String) throws -> Int {
        try database.read { db in try MessageRecord.filter(Column("accountID") == accountID).fetchCount(db) }
    }

    /// Every message in the archive, all accounts together.
    public func messageCount() throws -> Int {
        try database.read { db in try MessageRecord.fetchCount(db) }
    }

    /// Identifies this index file; a rebuilt one gets a new ID.
    func indexID() throws -> String {
        try database.read { db in try String.fetchOne(db, sql: "SELECT id FROM indexInfo") ?? "" }
    }

    /// Every message's number, most recently received first. A few MB even for a very big archive.
    func messageIDsNewestFirst() throws -> [Int64] {
        try database.read { db in try Int64.fetchAll(db, sql: "SELECT id FROM message ORDER BY internalDate DESC, id DESC") }
    }

    /// The messages with these numbers, in no particular order.
    func messages(ids: [Int64]) throws -> [MessageRecord] {
        try database.read { db in try MessageRecord.fetchAll(db, keys: ids) }
    }

    /// How many folder entries (message + folder pairs) the account has. Grows when new mail is saved
    /// and also when mail that's already archived is found in another folder.
    public func linkCount(accountID: String) throws -> Int {
        try database.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM messageFolder JOIN folder ON folder.id = messageFolder.folderID WHERE folder.accountID = ?
                """, arguments: [accountID]) ?? 0
        }
    }

    /// UIDs that vanished from a folder: drop their links, remembering the folder each message was in.
    /// Call `flagDeletedOnServer` once every folder has synced, so mail that merely moved to a folder synced
    /// later is never reported as deleted.
    public func unlinkUIDs(_ uids: [Int64], folderID: Int64) throws {
        guard !uids.isEmpty else { return }
        try database.write { db in
            // Chunks keep each statement well under SQLite's parameter limit.
            for chunk in Self.chunks(uids) {
                let marks = databaseQuestionMarks(count: chunk.count)
                try db.execute(
                    sql: "UPDATE message SET lastFolderID = ? WHERE id IN (SELECT messageID FROM messageFolder WHERE folderID = ? AND uid IN (\(marks)))",
                    arguments: StatementArguments([folderID, folderID] + chunk)
                )
                try db.execute(
                    sql: "DELETE FROM messageFolder WHERE folderID = ? AND uid IN (\(marks))",
                    arguments: StatementArguments([folderID] + chunk)
                )
            }
        }
    }

    /// Flags the account's messages that are in no folder on the server anymore: removed from every
    /// folder, or only in folders that are gone. Their files stay. Returns how many were newly flagged.
    ///
    /// Works from what the index holds, not from what one run saw, so a run that was cut off after
    /// removing links doesn't leave deleted mail unflagged. `uncertain` names folders that couldn't be
    /// read properly this time; mail last seen there waits for a run that can.
    @discardableResult
    public func flagDeletedOnServer(accountID: String, uncertain: [String] = []) throws -> Int {
        try database.write { db in
            let uncertainIDs = try FolderState
                .filter(Column("accountID") == accountID && uncertain.contains(Column("name")))
                .fetchAll(db).compactMap(\.id)
            try db.execute(
                sql: """
                    UPDATE message SET deletedOnServer = 1
                    WHERE accountID = ? AND deletedOnServer = 0
                      AND (lastFolderID IS NOT NULL OR id IN (
                          SELECT messageID FROM messageFolder JOIN folder ON folder.id = folderID WHERE missingSince IS NOT NULL))
                      AND IFNULL(lastFolderID, -1) NOT IN (\(databaseQuestionMarks(count: uncertainIDs.count)))
                      AND NOT EXISTS (
                          SELECT 1 FROM messageFolder JOIN folder ON folder.id = folderID
                          WHERE messageFolder.messageID = message.id AND missingSince IS NULL)
                    """,
                arguments: StatementArguments([accountID]) + StatementArguments(uncertainIDs)
            )
            return db.changesCount
        }
    }

    private static func chunks(_ values: [Int64]) -> [[Int64]] {
        stride(from: 0, to: values.count, by: 500).map { Array(values[$0..<min($0 + 500, values.count)]) }
    }

    private static func link(_ db: Database, messageID: Int64, folderID: Int64, uid: Int64) throws {
        try db.execute(
            sql: "INSERT OR REPLACE INTO messageFolder (messageID, folderID, uid) VALUES (?, ?, ?)",
            arguments: [messageID, folderID, uid]
        )
        // A message seen on the server again (moved back, restored) is no longer deleted there.
        try db.execute(sql: "UPDATE message SET deletedOnServer = 0 WHERE id = ? AND deletedOnServer = 1", arguments: [messageID])
    }

    private static func replaceLabels(_ db: Database, messageID: Int64, labels: [String]) throws {
        try db.execute(sql: "DELETE FROM messageLabel WHERE messageID = ?", arguments: [messageID])
        for label in Set(labels) {
            try db.execute(sql: "INSERT INTO messageLabel (messageID, label) VALUES (?, ?)", arguments: [messageID, label])
        }
    }

    // MARK: Runs

    public func startRun(now: Date = Date()) throws -> Int64 {
        try database.write { db in
            var run = RunRecord(startedAt: now, status: .running, messagesAdded: 0)
            try run.insert(db)
            guard let id = run.id else { preconditionFailure("insert did not set an id") }
            return id
        }
    }

    public func finishRun(_ runID: Int64, status: RunStatus, messagesAdded: Int, now: Date = Date()) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE run SET status = ?, messagesAdded = ?, finishedAt = ? WHERE id = ?",
                arguments: [status.rawValue, messagesAdded, now, runID]
            )
        }
    }

    public func recordError(runID: Int64, accountID: String?, folder: String?, message: String, now: Date = Date()) throws {
        try database.write { db in
            var error = RunErrorRecord(runID: runID, accountID: accountID, folder: folder, message: message, occurredAt: now)
            try error.insert(db)
        }
    }

    /// Most recent runs first.
    public func runs(limit: Int = 10) throws -> [RunRecord] {
        try database.read { db in try RunRecord.order(Column("startedAt").desc, Column("id").desc).limit(limit).fetchAll(db) }
    }

    public func errors(runID: Int64) throws -> [RunErrorRecord] {
        try database.read { db in try RunErrorRecord.filter(Column("runID") == runID).order(Column("id")).fetchAll(db) }
    }

    /// Names of the tables in the index (for tests and diagnostics).
    public func tableNames() throws -> [String] {
        try database.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%' ORDER BY name")
        }
    }
}
