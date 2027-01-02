// ArchiveBrowser.swift — what the app's main window shows: the accounts with their folders and labels,
// the emails in one of them, and the content of an email. Only reads.
//
// A mailbox's emails are listed in two steps: first all their numbers, newest first (8 bytes each, so
// even a huge folder is small), then the details of one page at a time. Mail that arrives meanwhile
// can't shift the pages.
//
// Keep an ArchiveBrowser only until the next reload: rebuilding the index replaces the file, and an
// open one would keep reading the old version.

import Foundation
import GRDB

/// Something in the sidebar. Names and not row numbers, so a selection survives a rebuilt index.
public enum Mailbox: Hashable, Sendable {
    /// Every email of every account.
    case everything
    case account(String)
    case folder(account: String, name: String)
    case label(account: String, name: String)
}

public struct BrowserAccount: Equatable, Sendable, Identifiable {
    public struct Item: Equatable, Sendable, Identifiable {
        public var mailbox: Mailbox
        public var name: String
        public var messages: Int
        /// The folder was deleted or renamed on the server.
        public var isMissing = false

        public var id: Mailbox { mailbox }
    }

    /// The lowercased email address.
    public var id: String
    public var messages: Int
    /// Without Gmail's All Mail, which is the same as the whole account.
    public var folders: [Item]
    public var labels: [Item]
}

public struct ArchiveBrowser: Sendable {
    public enum Result: Sendable {
        case noDestination
        /// See `RunHistory.Result.destinationUnavailable`.
        case destinationUnavailable
        case noBackups
        case ready(ArchiveBrowser)
    }

    public enum MessageError: Error, Equatable, CustomStringConvertible {
        case archiveUnavailable
        case fileMissing(String)
        case unreadable(String)

        public var description: String {
            switch self {
            case .archiveUnavailable: return "The backup folder isn't available. Is the drive or NAS share mounted?"
            case .fileMissing(let path): return "This email's file is missing from the backup folder: \(path)"
            case .unreadable(let reason): return "This email's file couldn't be read: \(reason)"
            }
        }
    }

    public let root: URL
    let index: IndexStore

    public static func open(config: AppConfig, supportDirectory: URL) throws -> Result {
        guard let destination = config.destination else { return .noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return .destinationUnavailable }
        guard let marker = try ArchiveMarker.open(at: root) else { return .noBackups }
        let indexURL = marker.indexURL(supportDirectory: supportDirectory)
        // Don't create an empty index just to read it.
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return .noBackups }
        let index = try IndexStore(url: indexURL)
        guard try index.messageCount() > 0 else { return .noBackups }
        return .ready(ArchiveBrowser(root: root, index: index))
    }

    // MARK: Lists

    public func accounts() throws -> [BrowserAccount] { try index.browserAccounts() }

    /// Numbers of all emails in `mailbox`, newest first.
    public func messageIDs(in mailbox: Mailbox) throws -> [Int64] { try index.messageIDs(in: mailbox) }

    /// The emails with these numbers, in the same order. Numbers that no longer exist are left out.
    public func messages(_ ids: some Sequence<Int64>) throws -> [MessageRecord] {
        let ids = Array(ids)
        let found = Dictionary(uniqueKeysWithValues: try index.messages(ids: ids).compactMap { message in message.id.map { ($0, message) } })
        return ids.compactMap { found[$0] }
    }

    // MARK: One email

    public func fileURL(_ message: MessageRecord) -> URL { root.appendingPathComponent(message.path) }

    /// Reads the whole email from its file. Can take a while on a NAS.
    public func read(_ message: MessageRecord) throws -> MIMEMessage {
        do {
            return MIMEMessage(try Data(contentsOf: fileURL(message)))
        } catch {
            throw problem(with: message, error)
        }
    }

    /// Copies the email's file, so other programs never get hold of the one in the archive.
    public func copy(_ message: MessageRecord, into directory: URL) throws -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(fileURL(message).lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try FileManager.default.copyItem(at: fileURL(message), to: copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw problem(with: message, error)
        }
        return copy
    }

    /// Why a file couldn't be read: the whole archive is away, or only this file.
    private func problem(with message: MessageRecord, _ error: any Error) -> MessageError {
        let files = FileManager.default
        guard files.fileExists(atPath: root.appendingPathComponent(ArchiveMarker.fileName).path) else { return .archiveUnavailable }
        guard files.fileExists(atPath: fileURL(message).path) else { return .fileMissing(message.path) }
        return .unreadable((error as NSError).localizedDescription)
    }
}

extension IndexStore {
    func browserAccounts() throws -> [BrowserAccount] {
        struct Count: Decodable, FetchableRecord {
            var accountID: String
            var name: String
            var role: String?
            var messages: Int
            var isMissing: Bool
        }
        return try database.read { db in
            // Mail deleted from a folder on the server still counts as being in it, like in the Summary tab.
            let folders = try Count.fetchAll(db, sql: """
                SELECT accountID, name, role, missingSince IS NOT NULL AS isMissing,
                       (SELECT COUNT(DISTINCT messageID) FROM messageFolder WHERE folderID = folder.id)
                       + (SELECT COUNT(*) FROM message WHERE lastFolderID = folder.id AND deletedOnServer = 1
                          AND NOT EXISTS (SELECT 1 FROM messageFolder WHERE messageFolder.messageID = message.id)) AS messages
                FROM folder
                """)
            let labels = try Count.fetchAll(db, sql: """
                SELECT accountID, label AS name, NULL AS role, 0 AS isMissing, COUNT(*) AS messages
                FROM messageLabel JOIN message ON message.id = messageID GROUP BY accountID, label
                """)
            let accounts = try Row.fetchAll(db, sql: "SELECT accountID, COUNT(*) AS messages FROM message GROUP BY accountID ORDER BY accountID")
            return accounts.map { row in
                let id: String = row["accountID"]
                func items(_ counts: [Count], _ mailbox: (Count) -> Mailbox, _ title: (String) -> String) -> [BrowserAccount.Item] {
                    counts.filter { $0.accountID == id && $0.messages > 0 }
                        .map { BrowserAccount.Item(mailbox: mailbox($0), name: title($0.name), messages: $0.messages, isMissing: $0.isMissing) }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
                return BrowserAccount(
                    id: id, messages: row["messages"],
                    folders: items(folders.filter { $0.role != FolderRole.all.rawValue }, { .folder(account: id, name: $0.name) }, { $0 }),
                    // Gmail's own labels start with a backslash: "\Inbox".
                    labels: items(labels, { .label(account: id, name: $0.name) }, { $0.hasPrefix("\\") ? String($0.dropFirst()) : $0 })
                )
            }
        }
    }

    func messageIDs(in mailbox: Mailbox) throws -> [Int64] {
        let order = "ORDER BY internalDate DESC, id DESC"
        return try database.read { db in
            switch mailbox {
            case .everything:
                return try Int64.fetchAll(db, sql: "SELECT id FROM message \(order)")
            case .account(let account):
                return try Int64.fetchAll(db, sql: "SELECT id FROM message WHERE accountID = ? \(order)", arguments: [account])
            case .folder(let account, let name):
                guard let folder = try Int64.fetchOne(
                    db, sql: "SELECT id FROM folder WHERE accountID = ? AND name = ?", arguments: [account, name]
                ) else { return [] }
                // UNION also drops the second of two copies of an email in the same folder.
                return try Int64.fetchAll(db, sql: """
                    SELECT id FROM (
                        SELECT message.id, internalDate FROM messageFolder JOIN message ON message.id = messageID WHERE folderID = ?
                        UNION
                        SELECT id, internalDate FROM message WHERE lastFolderID = ? AND deletedOnServer = 1
                            AND NOT EXISTS (SELECT 1 FROM messageFolder WHERE messageFolder.messageID = message.id)
                    ) \(order)
                    """, arguments: [folder, folder])
            case .label(let account, let name):
                return try Int64.fetchAll(db, sql: """
                    SELECT message.id FROM messageLabel JOIN message ON message.id = messageID
                    WHERE label = ? AND accountID = ? \(order)
                    """, arguments: [name, account])
            }
        }
    }
}
