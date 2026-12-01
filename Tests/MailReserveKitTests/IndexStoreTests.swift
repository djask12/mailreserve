// IndexStoreTests.swift — the index schema and the bookkeeping the sync engine relies on.

import Foundation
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
        #expect(try IndexStore.inMemory().tableNames() == ["account", "folder", "message", "messageFolder", "messageLabel", "run", "runError"])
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
        try store.saveFolder(inbox)

        try store.resetFolder(inboxID, uidValidity: 2)
        #expect(try store.uids(folderID: inboxID).isEmpty)
        let reloaded = try #require(try store.folder(accountID: "me@yahoo.com", name: "INBOX"))
        #expect(reloaded.highestUID == 0 && reloaded.uidValidity == 2)
        #expect(try store.messageCount(accountID: "me@yahoo.com") == 2)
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
        let deleted = try #require(try store.addMessage(message(.messageID("deleted@x"), path: "d.eml"), folderID: inbox, uid: 2).id)
        try store.linkMessage(moved, folderID: other, uid: 50)

        #expect(try store.unlinkUIDs([], folderID: inbox).isEmpty)
        let affected = try store.unlinkUIDs([1, 2, 99], folderID: inbox)
        #expect(Set(affected) == [moved, deleted])
        #expect(try store.uids(folderID: inbox).isEmpty)
        #expect(try store.flagUnlinked([]) == 0)
        #expect(try store.flagUnlinked(affected) == 1)
        #expect(try store.message(accountID: "me@yahoo.com", identity: .messageID("deleted@x"))?.deletedOnServer == true)
        #expect(try store.message(accountID: "me@yahoo.com", identity: .messageID("moved@x"))?.deletedOnServer == false)
        #expect(try store.flagUnlinked(affected) == 0, "already flagged")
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
