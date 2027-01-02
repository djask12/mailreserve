// SearchStore.swift — search.sqlite: the text of every email, arranged for fast searching (SQLite's
// FTS5). It sits next to index.sqlite on the Mac and can be thrown away and rebuilt from the .eml files.
//
// Two connections, for a reason:
//   - `writer` adds emails and knows only search.sqlite. If index.sqlite were attached to it, every
//     write here would also lock index.sqlite and hold up a running backup.
//   - `reader` searches. It is read-only and has index.sqlite attached (as "mail"), for dates,
//     folders and labels.
//
// prefix='2 3 4' keeps a list of word beginnings, for searching while typing. Without it, looking up
// "wor" in 300,000 emails took 15 seconds.
//
// The index doesn't keep a copy of the text (content=''), which makes it much smaller.

import Foundation
import GRDB

/// What is indexed for one email.
public struct SearchDocument: Equatable, Sendable {
    public var messageID: Int64
    public var subject = ""
    public var sender = ""
    public var recipients = ""
    public var body = ""
    public var attachmentNames: [String] = []

    public init(messageID: Int64) {
        self.messageID = messageID
    }
}

/// One email found by a search.
public struct SearchHit: Equatable, Sendable, Decodable, FetchableRecord, Identifiable {
    public var id: Int64
    public var accountID: String
    /// Relative to the archive root.
    public var path: String
    public var internalDate: Date
    public var subject: String?
    public var sender: String?
    public var deletedOnServer: Bool
    public var hasAttachment: Bool
    /// The start of the email's text, on one line.
    public var preview: String
}

public enum SearchStoreError: Error, Equatable, CustomStringConvertible {
    case replaced

    public var description: String { "The index was rebuilt in the meantime. Start again to continue." }
}

public final class SearchStore: Sendable {
    /// Increase when the tables, or the way text is read from emails, change: search is then rebuilt.
    static let formatVersion = 1
    static let previewLength = 200
    /// An email that can't be read is tried again in later passes, up to this many times.
    static let maxAttempts = 3

    private let identity: String
    private let writer: DatabaseQueue
    private let reader: DatabaseQueue

    /// Opens (or creates) the search index that goes with `index`. One that was made for a different
    /// index.sqlite, or by a different version, is emptied: its message numbers mean nothing now.
    public init(url: URL, indexURL: URL, index: IndexStore) throws {
        var configuration = Configuration()
        // Write-ahead logging: searching works while emails are being added.
        configuration.journalMode = .wal
        configuration.busyMode = .timeout(30)
        configuration.qos = .utility
        writer = try DatabaseQueue(path: url.path, configuration: configuration)
        identity = "\(Self.formatVersion)/\(try index.indexID())"
        try Self.prepare(writer, identity: identity)

        var readOnly = Configuration()
        readOnly.readonly = true
        readOnly.busyMode = .timeout(10)
        readOnly.prepareDatabase { db in
            try db.execute(sql: "ATTACH DATABASE ? AS mail", arguments: [indexURL.path])
        }
        reader = try DatabaseQueue(path: url.path, configuration: readOnly)
    }

    /// Empties the search index, so every email is read again.
    func removeAll() throws { try Self.prepare(writer, identity: identity, evenIfCurrent: true) }

    private static func prepare(_ writer: DatabaseQueue, identity: String, evenIfCurrent: Bool = false) throws {
        // One transaction, so another process never sees it half done.
        try writer.write { db in
            if !evenIfCurrent, try db.tableExists("searchInfo"), try String.fetchOne(db, sql: "SELECT identity FROM searchInfo") == identity { return }
            try db.execute(sql: """
                DROP TABLE IF EXISTS searchInfo;
                DROP TABLE IF EXISTS document;
                DROP TABLE IF EXISTS messageText;
                CREATE TABLE searchInfo (identity TEXT NOT NULL);
                CREATE TABLE document (
                    messageID INTEGER PRIMARY KEY,
                    hasAttachment BOOLEAN NOT NULL DEFAULT 0,
                    preview TEXT NOT NULL DEFAULT '',
                    attempts INTEGER NOT NULL DEFAULT 0,
                    error TEXT
                );
                CREATE VIRTUAL TABLE messageText USING fts5(
                    subject, sender, recipients, body, attachments,
                    content='', tokenize="unicode61 remove_diacritics 2", prefix='2 3 4'
                );
                """)
            try db.execute(sql: "INSERT INTO searchInfo (identity) VALUES (?)", arguments: [identity])
        }
    }

    // MARK: Adding emails

    /// Adds emails, and notes the ones that couldn't be read, in one transaction. Emails that are
    /// already there are skipped, so two indexers at once (the app and the CLI) do no harm.
    public func add(_ documents: [SearchDocument], failures: [Int64: String] = [:]) throws {
        try writer.write { db in
            // The archive's index was rebuilt while these emails were being read (by another program), so
            // their numbers now belong to other emails.
            guard try String.fetchOne(db, sql: "SELECT identity FROM searchInfo") == identity else { throw SearchStoreError.replaced }
            let isIndexed = try db.cachedStatement(sql: "SELECT 1 FROM document WHERE messageID = ? AND error IS NULL")
            let addText = try db.cachedStatement(sql: """
                INSERT INTO messageText (rowid, subject, sender, recipients, body, attachments) VALUES (?, ?, ?, ?, ?, ?)
                """)
            let addDocument = try db.cachedStatement(sql: """
                INSERT OR REPLACE INTO document (messageID, hasAttachment, preview) VALUES (?, ?, ?)
                """)
            for document in documents {
                if try Bool.fetchOne(isIndexed, arguments: [document.messageID]) == true { continue }
                try addText.execute(arguments: [
                    document.messageID, document.subject, document.sender, document.recipients, document.body,
                    document.attachmentNames.joined(separator: "\n"),
                ])
                try addDocument.execute(arguments: [
                    document.messageID, !document.attachmentNames.isEmpty, Self.preview(document.body),
                ])
            }
            for (messageID, message) in failures {
                try db.execute(sql: """
                    INSERT INTO document (messageID, attempts, error) VALUES (?, 1, ?)
                    ON CONFLICT (messageID) DO UPDATE SET attempts = attempts + 1, error = excluded.error WHERE error IS NOT NULL
                    """, arguments: [messageID, message])
            }
        }
    }

    /// Emails that need no more work: indexed, or given up on.
    func finishedIDs() throws -> Set<Int64> {
        try writer.read { db in
            try Int64.fetchSet(db, sql: "SELECT messageID FROM document WHERE error IS NULL OR attempts >= ?", arguments: [Self.maxAttempts])
        }
    }

    public func indexedCount() throws -> Int {
        try writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM document WHERE error IS NULL") ?? 0 }
    }

    /// Emails that couldn't be read, with the reason.
    public func failures() throws -> [Int64: String] {
        try writer.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT messageID, error FROM document WHERE error IS NOT NULL")
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["messageID"], $0["error"]) })
        }
    }

    static func preview(_ body: String) -> String {
        // Looks at a little more than it keeps, because runs of spaces shrink to one.
        let words = body.prefix(previewLength * 4).split(whereSeparator: \.isWhitespace)
        return String(words.joined(separator: " ").prefix(previewLength))
    }

    // MARK: Searching

    public func search(_ query: SearchQuery, limit: Int = 100, offset: Int = 0) throws -> [SearchHit] {
        guard let (sql, arguments) = Self.conditions(query) else { return [] }
        let order = Self.order(query)
        return try reader.read { db in
            try SearchHit.fetchAll(db, sql: """
                SELECT message.id, message.accountID, message.path, message.internalDate, message.subject, message.sender,
                       message.deletedOnServer, IFNULL(document.hasAttachment, 0) AS hasAttachment,
                       IFNULL(document.preview, '') AS preview
                \(sql) ORDER BY \(order) LIMIT ? OFFSET ?
                """, arguments: arguments + [limit, offset])
        }
    }

    /// Numbers of all matching emails, in the order the query asks for. The app loads their details a page
    /// at a time. Cancelling the task stops SQLite in the middle, so a slow search never holds up the next.
    public func messageIDs(_ query: SearchQuery) async throws -> [Int64] {
        try Task.checkCancellation()
        guard let (sql, arguments) = Self.conditions(query) else { return [] }
        let order = Self.order(query)
        return try await reader.read { db in
            try Int64.fetchAll(db, sql: "SELECT message.id \(sql) ORDER BY \(order)", arguments: arguments)
        }
    }

    /// How many emails match, without loading them.
    public func count(_ query: SearchQuery) throws -> Int {
        guard let (sql, arguments) = Self.conditions(query) else { return 0 }
        return try reader.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) \(sql)", arguments: arguments) ?? 0 }
    }

    private static func order(_ query: SearchQuery) -> String {
        // Without words there's nothing to rank by.
        query.match != .everything && query.sort == .bestMatch ? "messageText.rank" : "message.internalDate DESC, message.id DESC"
    }

    /// The FROM and WHERE of a search, or nil when nothing can match.
    private static func conditions(_ query: SearchQuery) -> (sql: String, arguments: StatementArguments)? {
        var tables = "FROM mail.message AS message LEFT JOIN document ON document.messageID = message.id"
        var conditions: [String] = []
        var arguments = StatementArguments()
        switch query.match {
        case .nothing:
            return nil
        case .everything:
            break
        case .expression(let expression):
            // CROSS JOIN makes SQLite start from the words, which narrow things down most.
            tables = """
                FROM messageText CROSS JOIN mail.message AS message ON message.id = messageText.rowid
                LEFT JOIN document ON document.messageID = message.id
                """
            conditions.append("messageText MATCH ?")
            arguments += [expression]
        }
        if let after = query.after {
            conditions.append("message.internalDate >= ?")
            arguments += [after]
        }
        if let before = query.before {
            conditions.append("message.internalDate < ?")
            arguments += [before]
        }
        if let accountID = query.accountID {
            conditions.append("message.accountID = ?")
            arguments += [accountID]
        }
        if let hasAttachment = query.hasAttachment {
            conditions.append("IFNULL(document.hasAttachment, 0) = ?")
            arguments += [hasAttachment]
        }
        if let folder = query.folder {
            // Also mail that was deleted from the folder on the server, like the Summary tab. The folder's
            // emails are collected once; asking "is it in the folder?" for each email of a big archive was slow.
            conditions.append("""
                message.id IN (
                    SELECT link.messageID FROM mail.folder AS folder JOIN mail.messageFolder AS link ON link.folderID = folder.id
                        WHERE folder.name = ? COLLATE NOCASE
                    UNION SELECT messageID FROM mail.messageLabel WHERE label = ? COLLATE NOCASE
                    UNION SELECT gone.id FROM mail.folder AS folder JOIN mail.message AS gone ON gone.lastFolderID = folder.id
                        WHERE gone.deletedOnServer = 1 AND folder.name = ? COLLATE NOCASE)
                """)
            arguments += [folder, folder, folder]
        }
        return (conditions.isEmpty ? tables : "\(tables) WHERE \(conditions.joined(separator: " AND "))", arguments)
    }
}
