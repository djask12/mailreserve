// IndexStoreTests.swift — the index schema and the bookkeeping the sync engine relies on.

import Foundation
import GRDB
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("IndexStore")
struct IndexStoreTests {
    func makeStore() throws -> IndexStore {
        let store = try IndexStore.inMemory()
        try store.ensureAccount("me@yahoo.com", provider: .yahoo)
        return store
    }

    func message(_ identity: MessageIdentity, path: String = "me@yahoo.com/INBOX/a.eml") -> MessageRecord {
        MessageRecord(accountID: "me@yahoo.com", identity: identity, path: path,
                      internalDate: Date(timeIntervalSince1970: 1_700_000_000), size: 1234, subject: "Hi")
    }

    @Test("migrations create every table")
    func tables() throws {
        #expect(try IndexStore.inMemory().tableNames() == ["account", "folder", "indexInfo", "message", "messageFolder", "messageLabel", "run", "runError"])
    }

    @Test("an index on disk is created with its folder and reopens with its data")
    func onDisk() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("archives/abc/index.sqlite")
        try IndexStore(url: url).ensureAccount("me@gmail.com", provider: .gmail)
        let reopened = try IndexStore(url: url)
        let folder = try reopened.saveFolder(FolderState(accountID: "me@gmail.com", name: "[Gmail]/All Mail", role: "\\All"))
        #expect(folder.id != nil)
    }

    @Test("ensureAccount can run repeatedly")
    func accountIdempotent() throws {
        let store = try makeStore()
        try store.ensureAccount("me@yahoo.com", provider: .yahoo)
    }

    @Test("folder state is saved and updated in place")
    func folderState() throws {
        let store = try makeStore()
        #expect(try store.folder(accountID: "me@yahoo.com", name: "INBOX") == nil)
        var folder = try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "INBOX", uidValidity: 1259133339))
        folder.highestUID = 735_589
        try store.saveFolder(folder)
        let loaded = try #require(try store.folder(accountID: "me@yahoo.com", name: "INBOX"))
        #expect(loaded.id == folder.id)
        #expect(loaded.highestUID == 735_589)
        #expect(loaded.uidValidity == 1259133339)
    }

    @Test("a message is stored once per account; other folders and labels link to it")
    func dedupe() throws {
        let store = try makeStore()
        let inbox = try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "INBOX"))
        let archive = try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "Archive"))
        let identity = MessageIdentity.messageID("one@example.com")

        let stored = try store.addMessage(message(identity), folderID: try #require(inbox.id), uid: 10, labels: ["b", "a", "a"])
        let id = try #require(stored.id)
        #expect(try store.message(accountID: "me@yahoo.com", identity: identity)?.id == id)
        #expect(try store.message(accountID: "me@yahoo.com", identity: .messageID("other@example.com")) == nil)
        #expect(try store.labels(messageID: id) == ["a", "b"])

        // The same identity can't be stored twice: the second sighting links instead.
        #expect(throws: (any Error).self) { try store.addMessage(message(identity), folderID: try #require(archive.id), uid: 3) }
        try store.linkMessage(id, folderID: try #require(archive.id), uid: 3)
        #expect(try store.uids(folderID: try #require(archive.id)) == [3])
        #expect(try store.messageCount(accountID: "me@yahoo.com") == 1)

        try store.setLabels(["Receipts"], messageID: id)
        #expect(try store.labels(messageID: id) == ["Receipts"])
    }

    @Test("a UIDVALIDITY change forgets the folder's UIDs but keeps its messages")
    func reset() throws {
        let store = try makeStore()
        var inbox = try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "INBOX", uidValidity: 1))
        let inboxID = try #require(inbox.id)
        try store.addMessage(message(.messageID("a@x")), folderID: inboxID, uid: 1)
        try store.addMessage(message(.messageID("b@x"), path: "b.eml"), folderID: inboxID, uid: 2)
        inbox.highestUID = 2
        inbox.highestModSeq = 900
        try store.saveFolder(inbox)

        try store.resetFolder(inboxID, uidValidity: 2)
        #expect(try store.uids(folderID: inboxID).isEmpty)
        let reloaded = try #require(try store.folder(accountID: "me@yahoo.com", name: "INBOX"))
        #expect(reloaded.highestUID == 0 && reloaded.uidValidity == 2 && reloaded.highestModSeq == nil)
        #expect(try store.messageCount(accountID: "me@yahoo.com") == 2)
    }

    @Test("label updates apply by folder UID, count only real changes, and skip unknown UIDs")
    func updateLabels() throws {
        let store = try makeStore()
        let folderID = try #require(try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "All")).id)
        let a = try store.addMessage(message(.gmail(1)), folderID: folderID, uid: 10, labels: ["\\Inbox"])
        let b = try store.addMessage(message(.gmail(2), path: "b.eml"), folderID: folderID, uid: 11, labels: ["Work"])

        let changed = try store.updateLabels([
            LabelUpdate(uid: 10, labels: ["Receipts"]),  // changed
            LabelUpdate(uid: 11, labels: ["Work"]),      // same labels (a flag change)
            LabelUpdate(uid: 99, labels: ["Nope"]),      // not archived
        ], folderID: folderID)

        #expect(changed == 1)
        #expect(try store.labels(messageID: try #require(a.id)) == ["Receipts"])
        #expect(try store.labels(messageID: try #require(b.id)) == ["Work"])
        #expect(try store.updateLabels([], folderID: folderID) == 0)
    }

    @Test("an index from before v2 upgrades in place, keeping its data")
    func upgradeFromV1() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("index.sqlite")
        do {
            let v1 = try DatabaseQueue(path: url.path)
            try Schema.migrator.migrate(v1, upTo: "v1")
            try v1.write { db in
                try db.execute(sql: "INSERT INTO account (id, provider, createdAt) VALUES ('me@gmail.com', 'gmail', '2026-01-01')")
                try db.execute(sql: "INSERT INTO folder (accountID, name, highestUID) VALUES ('me@gmail.com', 'All', 147)")
            }
        }

        let folder = try #require(try IndexStore(url: url).folder(accountID: "me@gmail.com", name: "All"))
        #expect(folder.highestUID == 147)
        #expect(folder.highestModSeq == nil)
        #expect(folder.serverCount == nil && folder.serverCheckedAt == nil, "not checked until the next backup")
    }

    @Test("a write waits for another connection to finish reading, instead of failing the backup")
    func waitsWhenBusy() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("index.sqlite")
        let store = try IndexStore(url: url)
        let other = try DatabaseQueue(path: url.path)
        let reading = DispatchSemaphore(value: 0)
        let reader = Thread {
            try? other.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message")  // takes the read lock
                reading.signal()
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        reader.start()
        #expect(reading.wait(timeout: .now() + 5) == .success)
        try store.ensureAccount("me@yahoo.com", provider: .yahoo)
    }

    @Test("messages gone from the server are flagged, never removed")
    func deletedOnServer() throws {
        let store = try makeStore()
        let inbox = try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "INBOX"))
        let stored = try store.addMessage(message(.messageID("gone@x")), folderID: try #require(inbox.id), uid: 5)
        try store.markDeletedOnServer(messageIDs: [])
        try store.markDeletedOnServer(messageIDs: [try #require(stored.id)])
        #expect(try store.message(accountID: "me@yahoo.com", identity: .messageID("gone@x"))?.deletedOnServer == true)
        #expect(try store.messageCount(accountID: "me@yahoo.com") == 1)
    }

    @Test("unlinking vanished UIDs, then flagging only messages left in no folder")
    func unlinkAndFlag() throws {
        let store = try makeStore()
        let inbox = try #require(try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "INBOX")).id)
        let other = try #require(try store.saveFolder(FolderState(accountID: "me@yahoo.com", name: "2023 Mail")).id)
        let moved = try #require(try store.addMessage(message(.messageID("moved@x")), folderID: inbox, uid: 1).id)
        try store.addMessage(message(.messageID("deleted@x"), path: "d.eml"), folderID: inbox, uid: 2)
        try store.linkMessage(moved, folderID: other, uid: 50)

        try store.unlinkUIDs([], folderID: inbox)
        #expect(try store.uids(folderID: inbox) == [1, 2])
        try store.unlinkUIDs([1, 2, 99], folderID: inbox)
        #expect(try store.uids(folderID: inbox).isEmpty)
        #expect(try store.flagDeletedOnServer(accountID: "me@yahoo.com", uncertain: ["INBOX"]) == 0, "INBOX couldn't be read")
        #expect(try store.flagDeletedOnServer(accountID: "other@yahoo.com") == 0)
        #expect(try store.flagDeletedOnServer(accountID: "me@yahoo.com") == 1)
        #expect(try store.message(accountID: "me@yahoo.com", identity: .messageID("deleted@x"))?.deletedOnServer == true)
        #expect(try store.message(accountID: "me@yahoo.com", identity: .messageID("moved@x"))?.deletedOnServer == false)
        #expect(try store.flagDeletedOnServer(accountID: "me@yahoo.com") == 0, "already flagged")
    }

    @Test("runs and their errors are recorded, newest first")
    func runs() throws {
        let store = try makeStore()
        let first = try store.startRun(now: Date(timeIntervalSince1970: 100))
        try store.finishRun(first, status: .succeeded, messagesAdded: 78, now: Date(timeIntervalSince1970: 200))
        let second = try store.startRun(now: Date(timeIntervalSince1970: 300))
        try store.recordError(runID: second, accountID: "me@yahoo.com", folder: "INBOX", message: "Yahoo asked us to try again later.")
        try store.finishRun(second, status: .pausedByProvider, messagesAdded: 0)

        let runs = try store.runs()
        #expect(runs.map(\.id) == [second, first])
        #expect(runs[1].status == .succeeded && runs[1].messagesAdded == 78)
        #expect(runs[0].status == .pausedByProvider)
        #expect(try store.errors(runID: second).map(\.folder) == ["INBOX"])
    }
}
