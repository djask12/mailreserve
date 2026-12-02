// SyncEngineTests.swift — the sync engine against the fake server: full and incremental backups,
// crashes, moves, deletions, renumbering, Gmail, exclusions, and the Yahoo 10,000 cap.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

/// A temp archive, an in-memory index and an engine, plus helpers to run syncs.
final class SyncFixture {
    let directory: TemporaryDirectory
    let index: IndexStore
    let engine: SyncEngine
    let server: FakeMailServer
    var account: AccountConfig

    init(provider: Provider = .yahoo, gmail: Bool = false, batchSize: Int = 3) throws {
        directory = try TemporaryDirectory()
        index = try IndexStore.inMemory()
        engine = SyncEngine(index: index, layout: ArchiveLayout(root: directory.url), batchSize: batchSize)
        server = FakeMailServer(gmail: gmail)
        account = try AccountConfig(email: provider == .gmail ? "me@gmail.com" : "me@yahoo.com", provider: provider)
    }

    func sync() async throws -> AccountSyncReport {
        try await FakeIMAPService(server: server).withSession { session in
            try await engine.sync(account: account, session: session)
        }
    }

    /// Archived .eml files, relative to the archive root.
    var files: [String] {
        directory.relativeContents().filter { $0.hasSuffix(".eml") }
    }

    func contents(_ relativePath: String) throws -> [UInt8] {
        Array(try Data(contentsOf: directory.url.appendingPathComponent(relativePath)))
    }

    var messageCount: Int {
        get throws { try index.messageCount(accountID: account.id) }
    }
}

@Suite("SyncEngine")
struct SyncEngineTests {
    @Test("first run archives every message byte-for-byte, in the folder tree, in batches")
    func fullSync() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("2025 Mail/Q1")
        var raws: [[UInt8]] = []
        for n in 1...7 {
            let raw = FakeMailServer.message("m\(n)@x", subject: "Note \(n)")
            raws.append(raw)
            f.server.append(raw, to: n <= 4 ? "INBOX" : "2025 Mail/Q1")
        }

        let report = try await f.sync()
        #expect(report.added == 7)
        #expect(report.failed == 0 && report.errors.isEmpty)
        #expect(try f.messageCount == 7)
        #expect(f.files.count == 7)
        #expect(f.files.filter { $0.hasPrefix("me@yahoo.com/2025 Mail/Q1/2025/01/") }.count == 3)
        #expect(f.files.filter { $0.hasPrefix("me@yahoo.com/INBOX/2025/01/2025-01-02_Note-") }.count == 4)
        let stored = try Set(f.files.map { try f.contents($0) })
        #expect(stored == Set(raws))
        #expect(!f.directory.relativeContents().contains { $0.hasSuffix(".partial") })
    }

    @Test("a second run downloads nothing; a later run downloads only new mail")
    func incremental() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        for n in 1...5 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        _ = try await f.sync()

        f.server.clearDownloads()
        let second = try await f.sync()
        #expect(second.added == 0 && second.linked == 0)
        #expect(f.server.downloadedUIDs.isEmpty)

        let new = f.server.append(FakeMailServer.message("m6@x"), to: "INBOX")
        let third = try await f.sync()
        #expect(third.added == 1)
        #expect(f.server.downloadedUIDs == [new])
        #expect(f.files.count == 6)
    }

    @Test("a connection lost mid-download resumes with no duplicates and no half-written files")
    func crashAndResume() async throws {
        let f = try SyncFixture(batchSize: 4)
        f.server.addFolder("INBOX")
        for n in 1...10 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        f.server.dropConnectionAfterBodies = 6

        await #expect(throws: IMAPError.self) { try await f.sync() }
        #expect(try f.messageCount == 6)
        #expect(!f.directory.relativeContents().contains { $0.hasSuffix(".partial") })

        f.server.clearDownloads()
        let resumed = try await f.sync()
        #expect(resumed.added == 4)
        #expect(f.server.downloadedUIDs.count == 4, "only the messages not yet stored are downloaded")
        #expect(try f.messageCount == 10)
        #expect(f.files.count == 10)
    }

    @Test("the same message in two folders is stored once and linked twice")
    func crossFolderDuplicate() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Archive", attributes: ["\\Archive"])
        f.server.append(FakeMailServer.message("same@x"), to: "INBOX")
        f.server.append(FakeMailServer.message("same@x"), to: "Archive")
        f.server.append(FakeMailServer.message("dup@x"), to: "Archive")
        f.server.append(FakeMailServer.message("dup@x"), to: "Archive")  // twice in one batch

        let report = try await f.sync()
        #expect(report.added == 2)
        #expect(report.linked == 2)
        #expect(f.files.count == 2)
        #expect(f.server.downloadedUIDs.count == 2)
    }

    @Test("moving mail between folders (the owner's Yahoo clean-up) re-links without downloading or flagging")
    func moveBetweenFolders() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("2023 Mail")
        let uids = (1...3).map { f.server.append(FakeMailServer.message("m\($0)@x"), to: "INBOX") }
        _ = try await f.sync()

        for uid in uids { f.server.move(uid: uid, from: "INBOX", to: "2023 Mail") }
        f.server.clearDownloads()
        let report = try await f.sync()
        #expect(report.added == 0)
        #expect(report.linked == 3)
        #expect(report.deletedOnServer == 0)
        #expect(f.server.downloadedUIDs.isEmpty)
        let message = try #require(try f.index.message(accountID: f.account.id, identity: .messageID("m1@x")))
        #expect(!message.deletedOnServer)
        #expect(f.files.count == 3)
    }

    @Test("mail deleted on the server is flagged and its file kept; it's un-flagged if it comes back")
    func deletedOnServer() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Saved")
        let gone = f.server.append(FakeMailServer.message("gone@x"), to: "INBOX")
        f.server.append(FakeMailServer.message("kept@x"), to: "INBOX")
        _ = try await f.sync()

        f.server.remove(uid: gone, from: "INBOX")
        let report = try await f.sync()
        #expect(report.deletedOnServer == 1)
        #expect(try f.index.message(accountID: f.account.id, identity: .messageID("gone@x"))?.deletedOnServer == true)
        #expect(f.files.count == 2, "the file is never deleted")

        f.server.append(FakeMailServer.message("gone@x"), to: "Saved")
        _ = try await f.sync()
        #expect(try f.index.message(accountID: f.account.id, identity: .messageID("gone@x"))?.deletedOnServer == false)
    }

    @Test("a renumbered folder (new UIDVALIDITY) is rescanned without re-downloading")
    func uidValidityChange() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        for n in 1...4 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        _ = try await f.sync()

        f.server.renumber("INBOX")
        f.server.clearDownloads()
        let report = try await f.sync()
        let folder = try #require(report.folders.first)
        #expect(folder.uidValidityReset)
        #expect(folder.linked == 4 && folder.added == 0)
        #expect(report.deletedOnServer == 0)
        #expect(f.server.downloadedUIDs.isEmpty)
        #expect(f.files.count == 4)
    }

    @Test("Gmail: only All Mail, filed under All Mail, Gmail IDs as identity, labels recorded")
    func gmail() async throws {
        let f = try SyncFixture(provider: .gmail, gmail: true)
        f.server.addFolder("INBOX")
        f.server.addFolder("[Gmail]", attributes: ["\\Noselect", "\\HasChildren"])
        f.server.addFolder("[Gmail]/All Mail", attributes: ["\\All"])
        f.server.addFolder("[Gmail]/Spam", attributes: ["\\Junk"])
        f.server.append(FakeMailServer.message("in-inbox@x"), to: "INBOX", gmailID: 111)
        f.server.append(FakeMailServer.message("in-inbox@x"), to: "[Gmail]/All Mail", gmailID: 111, labels: ["\\Inbox", "Receipts"])
        f.server.append(FakeMailServer.message(nil, subject: "No id"), to: "[Gmail]/All Mail", gmailID: 222)
        f.server.append(FakeMailServer.message("spam@x"), to: "[Gmail]/Spam", gmailID: 333)

        let report = try await f.sync()
        #expect(report.folders.map(\.name) == ["[Gmail]/All Mail"])
        #expect(report.added == 2)
        #expect(f.files.allSatisfy { $0.hasPrefix("me@gmail.com/All Mail/") })
        let stored = try #require(try f.index.message(accountID: f.account.id, identity: .gmail(111)))
        #expect(try f.index.labels(messageID: try #require(stored.id)) == ["Receipts", "\\Inbox"])
        #expect(try f.index.message(accountID: f.account.id, identity: .gmail(222)) != nil)
    }

    @Test("Gmail without a visible All Mail folder explains what to change")
    func gmailMissingAllMail() async throws {
        let f = try SyncFixture(provider: .gmail, gmail: true)
        f.server.addFolder("INBOX")
        await #expect(throws: FolderSelectionError.gmailAllMailMissing) { try await f.sync() }
    }

    @Test("Spam and Trash are skipped; excluded and included folders are honoured")
    func folderRules() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Bulk", attributes: ["\\Junk"])
        f.server.addFolder("Trash", attributes: ["\\Trash"])
        f.server.addFolder("Unroll.me")
        for name in ["INBOX", "Bulk", "Trash", "Unroll.me"] { f.server.append(FakeMailServer.message("\(name)@x"), to: name) }

        f.account.excludedFolders = ["unroll.me"]
        #expect(try await f.sync().folders.map(\.name) == ["INBOX"])

        f.account.excludedFolders = []
        f.account.includedFolders = ["Bulk"]
        #expect(try await f.sync().folders.map(\.name) == ["Bulk"], "an explicitly included folder wins over its role")
    }

    @Test("a message without Message-ID is identified by its content and never stored twice")
    func contentHash() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Copy")
        f.server.append(FakeMailServer.message(nil, subject: "Anonymous"), to: "INBOX")
        f.server.append(FakeMailServer.message(nil, subject: "Anonymous"), to: "Copy")

        let report = try await f.sync()
        #expect(report.added == 1 && report.linked == 1)
        #expect(f.files.count == 1)
        let raw = FakeMailServer.message(nil, subject: "Anonymous")
        #expect(try f.index.message(accountID: f.account.id, identity: .contentHash(of: Data(raw))) != nil)
    }

    @Test("a truncated download isn't saved, holds the high-water mark, and succeeds next run")
    func truncatedRetry() async throws {
        let f = try SyncFixture(batchSize: 10)
        f.server.addFolder("INBOX")
        let uids = (1...4).map { f.server.append(FakeMailServer.message("m\($0)@x"), to: "INBOX") }
        f.server.truncateUID = uids[1]

        let first = try await f.sync()
        #expect(first.added == 3 && first.failed == 1)
        #expect(first.errors.count == 1)
        #expect(try f.index.folder(accountID: f.account.id, name: "INBOX")?.highestUID == Int64(uids[0]))

        f.server.truncateUID = nil
        f.server.clearDownloads()
        let second = try await f.sync()
        #expect(second.added == 1 && second.linked == 2)
        #expect(f.server.downloadedUIDs == [uids[1]])
        #expect(f.files.count == 4)
    }

    @Test("Yahoo folders at exactly 10,000 get a warning and no deletion flags from a capped listing")
    func yahooCap() async throws {
        let f = try SyncFixture(batchSize: 50)
        f.server.addFolder("INBOX")
        for n in 1...12 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        _ = try await f.sync()

        // Pretend the server now shows only the newest few, like Yahoo's 10,000 cap.
        f.server.folders[0].visibleLimit = 5
        let capped = FakeCappedServer.cap(f, exists: 10_000)
        let report = try await capped()
        #expect(report.warnings.contains { $0.contains("10,000") })
        #expect(report.deletedOnServer == 0)
    }

    @Test("a folder the server refuses is reported and the others still sync")
    func refusedFolder() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.append(FakeMailServer.message("ok@x"), to: "INBOX")
        let session = RefusingSession(server: f.server, refuse: "Ghost")
        let report = try await f.engine.sync(account: f.account, session: session)
        #expect(report.added == 1)
        #expect(report.folders.first { $0.name == "Ghost" }?.errors.first?.contains("EXAMINE failed") == true)
    }

    @Test("leftover staging files from a crash are cleaned up at the start of a run")
    func staleStaging() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        let staging = f.directory.url.appendingPathComponent("me@yahoo.com/.staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: staging.appendingPathComponent("1-1.eml.partial"))
        _ = try await f.sync()
        #expect(!f.directory.relativeContents().contains { $0.hasSuffix(".partial") })
    }
}

/// Reports EXISTS = 10,000 while listing only what the fake shows, to imitate Yahoo's cap.
enum FakeCappedServer {
    static func cap(_ f: SyncFixture, exists: Int) -> () async throws -> AccountSyncReport {
        {
            let session = CappedSession(server: f.server, reportedExists: exists)
            return try await f.engine.sync(account: f.account, session: session)
        }
    }
}

final class CappedSession: IMAPSession {
    let inner: FakeSession
    let reportedExists: Int
    init(server: FakeMailServer, reportedExists: Int) {
        inner = FakeSession(server: server)
        self.reportedExists = reportedExists
    }
    var capabilities: Set<String> { inner.capabilities }
    func listFolders() async throws -> [IMAPFolder] { try await inner.listFolders() }
    func examine(_ folder: IMAPFolder) async throws -> FolderStatus {
        var status = try await inner.examine(folder)
        status.exists = reportedExists
        return status
    }
    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] {
        try await inner.uids(inSequenceRange: range)
    }
    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] { try await inner.metadata(forUIDs: uids) }
    func labels(inUIDRange range: ClosedRange<UInt32>, changedSince: UInt64?) async throws -> [LabelUpdate] {
        try await inner.labels(inUIDRange: range, changedSince: changedSince)
    }
    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {
        try await inner.fetchBodies(uids: uids, into: receiver)
    }
}

/// Lists an extra folder that EXAMINE then refuses.
final class RefusingSession: IMAPSession {
    let inner: FakeSession
    let refuse: String
    init(server: FakeMailServer, refuse: String) {
        inner = FakeSession(server: server)
        self.refuse = refuse
    }
    var capabilities: Set<String> { inner.capabilities }
    func listFolders() async throws -> [IMAPFolder] { try await inner.listFolders() + [IMAPFolder(name: refuse)] }
    func examine(_ folder: IMAPFolder) async throws -> FolderStatus { try await inner.examine(folder) }
    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] { try await inner.uids(inSequenceRange: range) }
    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] { try await inner.metadata(forUIDs: uids) }
    func labels(inUIDRange range: ClosedRange<UInt32>, changedSince: UInt64?) async throws -> [LabelUpdate] {
        try await inner.labels(inUIDRange: range, changedSince: changedSince)
    }
    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {
        try await inner.fetchBodies(uids: uids, into: receiver)
    }
}
