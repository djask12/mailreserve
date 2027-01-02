// Schema.swift — the index database's tables, created by versioned migrations. Never edit a
// migration that has shipped; add a new one ("v2", ...) instead, so existing indexes upgrade.
//
// The index is a cache of what's in the .eml files plus sync bookkeeping (UIDs per folder). If it
// is lost, it can be rebuilt by rescanning the archive.

import Foundation
import GRDB

enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)  // lowercased email
                t.column("provider", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }

            // One row per IMAP folder, with the sync position for incremental runs.
            try db.create(table: "folder") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountID", .text).notNull().references("account", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("role", .text)  // \All, \Sent, ... when the server says
                t.column("uidValidity", .integer)
                t.column("highestUID", .integer).notNull().defaults(to: 0)
                t.column("lastSyncedAt", .datetime)
                t.uniqueKey(["accountID", "name"])
            }

            // One row per stored message: each message exists once per account (see MessageIdentity).
            try db.create(table: "message") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("accountID", .text).notNull().references("account", onDelete: .cascade)
                t.column("identity", .text).notNull()
                t.column("path", .text).notNull()  // relative to the archive root
                t.column("internalDate", .datetime).notNull()
                t.column("size", .integer).notNull()
                t.column("subject", .text)
                t.column("sender", .text)
                t.column("deletedOnServer", .boolean).notNull().defaults(to: false)
                t.column("addedAt", .datetime).notNull()
                t.uniqueKey(["accountID", "identity"])
            }

            // Which folders a message appears in, under which UID.
            try db.create(table: "messageFolder") { t in
                t.column("messageID", .integer).notNull().references("message", onDelete: .cascade)
                t.column("folderID", .integer).notNull().references("folder", onDelete: .cascade)
                t.column("uid", .integer).notNull()
                t.primaryKey(["folderID", "uid"])
            }
            try db.create(index: "messageFolder_messageID", on: "messageFolder", columns: ["messageID"])

            // Gmail labels.
            try db.create(table: "messageLabel") { t in
                t.column("messageID", .integer).notNull().references("message", onDelete: .cascade)
                t.column("label", .text).notNull()
                t.primaryKey(["messageID", "label"])
            }

            try db.create(table: "run") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("status", .text).notNull()
                t.column("messagesAdded", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "runError") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("runID", .integer).notNull().references("run", onDelete: .cascade)
                t.column("accountID", .text)
                t.column("folder", .text)
                t.column("message", .text).notNull()
                t.column("occurredAt", .datetime).notNull()
            }
        }

        // v2 (M1 PR 6): the folder's HIGHESTMODSEQ at the last label refresh, so the next run asks
        // Gmail only for messages changed since then (CONDSTORE). NULL until the first refresh.
        migrator.registerMigration("v2") { db in
            try db.alter(table: "folder") { t in
                t.add(column: "highestModSeq", .integer)
            }
        }

        // v3 (Summary tab): how many messages the server showed in the folder when a backup last opened
        // it, and when that was. NULL until the next backup checks the folder.
        migrator.registerMigration("v3") { db in
            try db.alter(table: "folder") { t in
                t.add(column: "serverCount", .integer)
                t.add(column: "serverCheckedAt", .datetime)
            }
        }

        // v4 (deleted folders): when a backup first found the folder gone from the server (NULL while it's
        // there), and the folder a message was last removed from, so a deleted email can still be shown
        // under the folder it came from.
        migrator.registerMigration("v4") { db in
            try db.alter(table: "folder") { t in
                t.add(column: "missingSince", .datetime)
            }
            try db.alter(table: "message") { t in
                t.add(column: "lastFolderID", .integer)
            }
        }

        // v5 (search): a name for this index file. search.sqlite refers to messages by their number here,
        // so it must be able to tell when the index was rebuilt and the numbers changed.
        migrator.registerMigration("v5") { db in
            try db.create(table: "indexInfo") { t in
                t.column("id", .text).notNull()
            }
            try db.execute(sql: "INSERT INTO indexInfo (id) VALUES (?)", arguments: [UUID().uuidString])
        }

        // v6 (main window): listing a mailbox newest first without sorting the whole archive.
        migrator.registerMigration("v6") { db in
            try db.create(index: "message_date", on: "message", columns: ["internalDate"])
            try db.create(index: "message_account_date", on: "message", columns: ["accountID", "internalDate"])
            try db.create(index: "message_lastFolder", on: "message", columns: ["lastFolderID"])
            try db.create(index: "messageLabel_label", on: "messageLabel", columns: ["label", "messageID"])
        }

        return migrator
    }
}
