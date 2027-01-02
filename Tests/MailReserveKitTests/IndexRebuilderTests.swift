// IndexRebuilderTests.swift — making the index again from the .eml files, and the backup after it:
// nothing downloaded twice, no duplicates, and the same folders, labels and deleted flags as before.

import Foundation
import GRDB
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

/// A backup folder with real runs against a fake server, whose index can be thrown away.
final class RebuildFixture {
    let archive = try! TemporaryDirectory()
    let support = try! TemporaryDirectory()
    let credentials = InMemoryCredentialStore()
    let server: FakeMailServer
    var config: AppConfig
    let email: String

    init(provider: Provider) throws {
        email = provider == .gmail ? "Me@gmail.com" : "me@yahoo.com"
        server = FakeMailServer(gmail: provider == .gmail)
        config = AppConfig(destination: archive.url.path)
        try config.add(AccountConfig(email: email, provider: provider))
        try credentials.setPassword("abcdefghijklmnop", for: email)
    }

    var indexURL: URL {
        get throws { try ArchiveMarker.openOrCreate(at: archive.url).indexURL(supportDirectory: support.url) }
    }
    var previousURL: URL { get throws { try indexURL.deletingLastPathComponent().appendingPathComponent("index.previous.sqlite") } }
    var unfinishedURL: URL { get throws { try indexURL.deletingLastPathComponent().appendingPathComponent("index.rebuilding.sqlite") } }

    @discardableResult
    func backup() async throws -> AccountSyncReport {
        let server = self.server
        let report = try await BackupRunner(
            config: config, credentials: credentials, supportDirectory: support.url,
            makeService: { _, _ in FakeIMAPService(server: server) }, retryPolicy: .never
        ).run()
        return try #require(report.accounts.first?.report)
    }

    var rebuilder: IndexRebuilder { IndexRebuilder(config: config, supportDirectory: support.url) }

    func deleteIndex() throws { try FileManager.default.removeItem(at: indexURL) }

    /// Everything in the index that matters, in a form that doesn't depend on row numbers. `filesOnly` leaves
    /// out what nothing can tell about mail that's gone from the server when there's no old index: Gmail's
    /// ID, the time of day and labels.
    func snapshot(filesOnly: Bool = false) throws -> [String] {
        try IndexStore(url: indexURL).database.read { db in
            try MessageRecord.order(Column("path")).fetchAll(db).map { message in
                let folders = try String.fetchAll(db, sql: """
                    SELECT folder.name || '#' || uid FROM messageFolder JOIN folder ON folder.id = folderID WHERE messageID = ? ORDER BY 1
                    """, arguments: [message.id])
                let labels = try String.fetchAll(db, sql: "SELECT label FROM messageLabel WHERE messageID = ? ORDER BY 1", arguments: [message.id])
                let last = try String.fetchOne(db, sql: "SELECT name FROM folder WHERE id = ?", arguments: [message.lastFolderID])
                let time = message.internalDate.timeIntervalSince1970
                let partial = filesOnly && message.deletedOnServer
                // Mail from a deleted folder can be linked to it or remember it; both mean the same.
                let gone = message.deletedOnServer ? "deleted from \(last ?? folders.first?.components(separatedBy: "#")[0] ?? "?")" : "there"
                return [
                    message.accountID, partial ? MessageIdentity(key: message.identity)?.shortHash ?? "?" : message.identity,
                    message.path, partial ? "day \(Int(time / 86_400))" : "\(time)", "\(message.size)",
                    message.subject ?? "-", message.sender ?? "-", gone,
                    message.deletedOnServer ? "" : folders.joined(separator: ","), partial ? "" : labels.joined(separator: ","),
                ].joined(separator: " | ")
            }
        }
    }

    var files: [String] { archive.relativeContents().filter { $0.hasSuffix(".eml") } }
}

/// Lines that differ, so a failure shows what's wrong.
private func changes(from before: [String], to after: [String]) -> [String] {
    before.filter { !after.contains($0) }.map { "- \($0)" } + after.filter { !before.contains($0) }.map { "+ \($0)" }
}

@Suite("Rebuilding the index")
struct IndexRebuilderTests {
    @Test("Yahoo: after a rebuild and a backup, everything is as it was, and nothing was downloaded")
    func yahoo() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        // The ":" is replaced on disk; "Old" will be deleted on the server.
        for name in ["INBOX", "Work: 2025/Q1", "Old"] { f.server.addFolder(name) }
        for n in 1...4 { f.server.append(FakeMailServer.message("m\(n)@x", subject: "=?UTF-8?Q?Caf=C3=A9?= \(n)"), to: "INBOX") }
        f.server.append(FakeMailServer.message("q@x"), to: "Work: 2025/Q1")
        f.server.append(FakeMailServer.message("m1@x", subject: "=?UTF-8?Q?Caf=C3=A9?= 1"), to: "Work: 2025/Q1")
        f.server.append(FakeMailServer.message("old@x"), to: "Old")
        try await f.backup()
        f.server.remove(uid: 2, from: "INBOX")
        f.server.folders.removeAll { $0.name == "Old" }
        #expect(try await f.backup().deletedOnServer == 2)
        let before = try f.snapshot()
        let files = f.files
        let runs = try IndexStore(url: f.indexURL).runs()
        func storedPaths() throws -> Set<[UInt8]> { Set(try IndexStore(url: f.indexURL).paths().map { Array($0.utf8) }) }
        let paths = try storedPaths()
        let oldID = try IndexStore(url: f.indexURL).indexID()

        let report = try await f.rebuilder.run()
        #expect(report == RebuildReport(messages: 6, oldIndex: .copied))
        let index = try IndexStore(url: f.indexURL)
        #expect(try index.runs() == runs)
        #expect(try index.indexID() != oldID, "search must notice that the numbers changed")
        #expect(FileManager.default.fileExists(atPath: try f.previousURL.path))
        #expect(!FileManager.default.fileExists(atPath: try f.unfinishedURL.path))
        #expect(!FileManager.default.fileExists(atPath: f.archive.url.appendingPathComponent(ArchiveLock.fileName).path))

        f.server.clearDownloads()
        let backup = try await f.backup()
        #expect(f.server.downloadedUIDs.isEmpty)
        #expect(backup.added == 0 && backup.failed == 0)
        #expect(backup.deletedOnServer == 0, "already known from the old index")
        #expect(try storedPaths() == paths, "accents spelled as before, byte for byte")
        let changed = changes(from: before, to: try f.snapshot())
        #expect(changed == [])
        #expect(f.files == files)
    }

    @Test("Gmail: the IDs that aren't in the files are restored, with labels", arguments: [true, false])
    func gmail(oldIndexExists: Bool) async throws {
        let f = try RebuildFixture(provider: .gmail)
        f.server.addFolder("[Gmail]/Alle Nachrichten", attributes: ["\\All"])
        for n in 1...5 {
            // Same Message-ID everywhere: only Gmail's own ID tells them apart.
            f.server.append(FakeMailServer.message("same@x", subject: "Note \(n)"), to: "[Gmail]/Alle Nachrichten", gmailID: UInt64(1000 + n), labels: ["\\Inbox", "L\(n)"])
        }
        try await f.backup()
        f.server.remove(uid: 3, from: "[Gmail]/Alle Nachrichten")
        try await f.backup()
        let before = try f.snapshot(filesOnly: !oldIndexExists)

        if !oldIndexExists { try f.deleteIndex() }
        let report = try await f.rebuilder.run()
        #expect(report == RebuildReport(messages: 5, oldIndex: oldIndexExists ? .copied : .none))
        #expect(try f.snapshot().allSatisfy { $0.contains("me@gmail.com | recovered:") } == !oldIndexExists)

        f.server.clearDownloads()
        let backup = try await f.backup()
        #expect(f.server.downloadedUIDs.isEmpty)
        #expect(backup.deletedOnServer == (oldIndexExists ? 0 : 1))
        let changed = changes(from: before, to: try f.snapshot(filesOnly: !oldIndexExists))
        #expect(changed == [])
        #expect(f.files.count == 5)
        let folders = try IndexStore(url: f.indexURL).totals().folders.map(\.name)
        #expect(folders == ["[Gmail]/Alle Nachrichten"], "the archive's \"All Mail\" isn't listed as a second folder")
    }

    @Test("an email moved to a folder that was then deleted stays under that folder")
    func movedThenDeleted() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        for name in ["INBOX", "2023 Mail"] { f.server.addFolder(name) }
        let uid = f.server.append(FakeMailServer.message("a@x"), to: "INBOX")
        f.server.append(FakeMailServer.message("b@x"), to: "INBOX")
        try await f.backup()
        f.server.move(uid: uid, from: "INBOX", to: "2023 Mail")
        try await f.backup()
        f.server.folders.removeAll { $0.name == "2023 Mail" }
        try await f.backup()

        _ = try await f.rebuilder.run()
        try await f.backup()
        let listed = try IndexStore(url: f.indexURL).totals().folders.filter { $0.kept + $0.messages > 0 }
        #expect(Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0.kept) }) == ["INBOX": 0, "2023 Mail": 1])
    }

    @Test("a recovered message is matched on hash, day and size together")
    func matching() throws {
        let index = try IndexStore.inMemory()
        let identity = MessageIdentity.gmail(42)
        let path = "me@gmail.com/All Mail/2025/01/2025-01-02_Hi_\(identity.shortHash).eml"
        let file = try #require(ArchivedFile(relativePath: path))
        let recovered = MessageIdentity.recovered(shortHash: identity.shortHash, path: path)
        #expect(MessageIdentity(key: recovered.key) == recovered)
        #expect(recovered.shortHash == identity.shortHash)
        _ = try index.addRebuilt([RebuiltMessage(file: file, accountID: "me@gmail.com", provider: .gmail, identity: recovered, size: 100)], now: Date())

        let time = file.day.addingTimeInterval(3_000)
        func find(_ identity: MessageIdentity, _ date: Date, _ size: Int, account: String = "me@gmail.com") throws -> Int64? {
            try index.archivedMessage(accountID: account, identity: identity, internalDate: date, size: size)
        }
        #expect(try find(.gmail(43), time, 100) == nil)
        #expect(try find(identity, time, 101) == nil)
        #expect(try find(identity, time.addingTimeInterval(86_400), 100) == nil)
        #expect(try find(identity, time, 100, account: "you@gmail.com") == nil)
        #expect(try find(identity, time, 100) != nil)
        let found = try #require(try index.message(accountID: "me@gmail.com", identity: identity))
        #expect(found.internalDate == time)
    }

    @Test("an email without a Message-ID is recognised by its content")
    func contentHash() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        f.server.addFolder("INBOX")
        f.server.append(FakeMailServer.message(nil, subject: "No ID"), to: "INBOX")
        try await f.backup()
        let before = try f.snapshot()
        _ = try await f.rebuilder.run()
        #expect(try await f.backup().added == 0)
        let changed = changes(from: before, to: try f.snapshot())
        #expect(changed == [])
        #expect(f.files.count == 1)
    }

    @Test("mail in a folder that's no longer backed up isn't flagged as deleted")
    func excludedFolder() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        for name in ["INBOX", "News"] { f.server.addFolder(name) }
        f.server.append(FakeMailServer.message("a@x"), to: "INBOX")
        f.server.append(FakeMailServer.message("b@x"), to: "News")
        try await f.backup()
        f.config.accounts[0].excludedFolders = ["News"]
        _ = try await f.rebuilder.run()
        #expect(try await f.backup().deletedOnServer == 0)
    }

    @Test("stopped partway: the old index stays, and the next rebuild carries on")
    func stopAndContinue() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        f.server.addFolder("INBOX")
        for n in 1...6 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        try await f.backup()
        let before = try f.snapshot()

        var rebuilder = f.rebuilder
        rebuilder.batchSize = 2
        let stopping = rebuilder
        await #expect(throws: CancellationError.self) {
            try await Task {
                _ = try await stopping.run { done, _ in if done == 2 { withUnsafeCurrentTask { $0?.cancel() } } }
            }.value
        }
        let changed = changes(from: before, to: try f.snapshot())
        #expect(changed == [])
        #expect(try IndexStore(url: f.unfinishedURL).messageCount() == 2)

        // A file that's gone by then must not stay in the new index.
        let first = try #require(try IndexStore(url: f.unfinishedURL).paths().first)
        try FileManager.default.removeItem(at: f.archive.url.appendingPathComponent(first))
        let steps = Recorder<Int>()
        let report = try await rebuilder.run { done, _ in steps.append(done) }
        #expect(steps.values == [1, 3, 5])
        #expect(report.messages == 5)
        #expect(try IndexStore(url: f.indexURL).paths() == Set(f.files))
    }

    @Test("a damaged index is replaced, and its leftover journal can't touch the new one")
    func damaged() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        f.server.addFolder("INBOX")
        f.server.append(FakeMailServer.message("a@x"), to: "INBOX")
        try await f.backup()
        let junk = Data("not a database, and long enough to be looked at".utf8)
        try junk.write(to: f.indexURL)
        let journal = try f.indexURL.path + "-journal"
        try junk.write(to: URL(fileURLWithPath: journal))
        try junk.write(to: f.unfinishedURL)

        let report = try await f.rebuilder.run()
        #expect(report == RebuildReport(messages: 1, oldIndex: .unreadable))
        #expect(!FileManager.default.fileExists(atPath: journal))
        #expect(try Data(contentsOf: f.previousURL) == junk)
        #expect(try IndexStore(url: f.indexURL).messageCount() == 1)

        // Again, now with an older "previous" in the way.
        #expect(try await f.rebuilder.run() == RebuildReport(messages: 1, oldIndex: .copied))
    }

    @Test("second copies are left out, unreadable files are reported, other files are ignored")
    func oddFiles() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        f.server.addFolder("INBOX")
        for n in 1...2 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        try await f.backup()
        let files = FileManager.default
        let original = f.archive.url.appendingPathComponent(f.files[0])
        let folder = original.deletingLastPathComponent()
        let copy = original.deletingPathExtension().lastPathComponent + "-2.eml"
        try files.copyItem(at: original, to: folder.appendingPathComponent(copy))
        // A folder can't be read as a file.
        try files.createDirectory(at: folder.appendingPathComponent("2025-01-02_Broken_0123abcd.eml"), withIntermediateDirectories: true)
        for stray in ["@eaDir/me@yahoo.com/INBOX/2025/01", "#recycle/me@yahoo.com/INBOX/2025/01"] {
            let url = f.archive.url.appendingPathComponent(stray)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            try files.copyItem(at: original, to: url.appendingPathComponent(original.lastPathComponent))
        }

        let report = try await f.rebuilder.run()
        #expect(report.messages == 2)
        #expect(report.duplicates == 1)
        #expect(report.unreadable.keys.map { $0 } == ["me@yahoo.com/INBOX/2025/01/2025-01-02_Broken_0123abcd.eml"])
    }

    @Test("refuses without a backup folder, a backup in it, any emails, or while a backup runs")
    func refusals() async throws {
        let f = try RebuildFixture(provider: .yahoo)
        await #expect(throws: BackupError.noDestination) { try await IndexRebuilder(config: AppConfig(), supportDirectory: f.support.url).run() }
        await #expect(throws: RebuildError.noArchive) { try await f.rebuilder.run() }
        _ = try IndexStore(url: f.indexURL)
        await #expect(throws: RebuildError.noEmails) { try await f.rebuilder.run() }
        #expect(!FileManager.default.fileExists(atPath: try f.previousURL.path))
        let lock = try ArchiveLock.acquire(at: f.archive.url)
        await #expect(throws: BackupError.self) { try await f.rebuilder.run() }
        lock.release()
        try FileManager.default.removeItem(at: f.archive.url)
        await #expect(throws: BackupError.destinationUnavailable(.missing(volumeLikelyUnmounted: false))) { try await f.rebuilder.run() }
        for error in [RebuildError.noArchive, .noEmails, .cannotList("x"), .archiveWentAway] { #expect(!error.description.isEmpty) }
    }

    @Test("reading a path back", arguments: [
        ("me@x.com/A/B/2025/01/2025-01-02_Hi-there_0123abcd.eml", true),
        ("me@x.com/A/2025/01/2025-01-02_Hi_0123abcd-2.eml", true),
        ("me@x.com/A/2025/01/2025-01-02_\u{200D}\u{200C}Hi\u{200D}_0123abcd.eml", true),
        ("me@x.com/\u{301}A/2025/01/2025-01-02_\u{301}Hi_0123abcd.eml", true),
        ("me@x.com/2025/01/2025-01-02_Hi_0123abcd.eml", false),
        ("me@x.com/A/2025/02/2025-01-02_Hi_0123abcd.eml", false),
        ("me@x.com/A/2025/13/2025-13-02_Hi_0123abcd.eml", false),
        ("me@x.com/A/2025/01/2025-01-02_Hi_0123abcd-x.eml", false),
        ("me@x.com/A/2025/01/2025-01-02_Hi_0123abcg.eml", false),
        ("me@x.com/A/2025/01/2025-01-02_a_b_0123abcd.eml", false),
        ("logs/A/2025/01/2025-01-02_Hi_0123abcd.eml", false),
        ("me@x.com/A/2025/01/note.eml", false),
    ])
    func paths(path: String, isOurs: Bool) {
        #expect((ArchivedFile(relativePath: path) != nil) == isOurs)
    }

    @Test("a path gives back what ArchiveLayout put in it")
    func roundTrip() throws {
        let layout = ArchiveLayout(root: URL(fileURLWithPath: "/a"))
        let identity = MessageIdentity.messageID("x@y")
        let date = Date(timeIntervalSince1970: 1_735_855_389)
        let url = layout.messageURL(email: "Me@X.com", folderPath: ["Büro", "Q1"], internalDate: date, subject: "Été_1", identity: identity)
        let file = try #require(ArchivedFile(relativePath: layout.relativePath(of: url).decomposedStringWithCanonicalMapping))
        #expect(file.accountDirectory == "me@x.com" && file.folderPath == ["Büro", "Q1"] && file.shortHash == identity.shortHash)
        #expect(ArchivedFile.isSameDay(file.day, date) && ArchivedFile.isNoon(file.day) && !ArchivedFile.isNoon(date))
        #expect(Array(file.folderPath[0].utf8) == Array("Büro".precomposedStringWithCanonicalMapping.utf8))
    }
}

@Suite("Emptying the search index")
struct SearchResetTests {
    @Test("emptied, or replaced if it's too damaged to open; an indexer left from before can't add to it")
    func reset() async throws {
        let f = try SearchFixture()
        let id = try f.add("hello")
        try await f.indexAll()
        func emptied() throws -> SearchArchive? {
            let result = try SearchArchive.open(config: AppConfig(destination: f.root.path), supportDirectory: f.support, emptyingSearch: true)
            if case .ready(let archive) = result { return archive } else { return nil }
        }
        #expect(try emptied()?.progress() == SearchProgress(indexed: 0, total: 1))
        try await f.indexAll()
        #expect(try f.search(SearchQuery(text: "hello")) == [id])

        // Another program rebuilds the index while this one is indexing.
        let old = try f.archive()
        try await f.index.database.write { db in try db.execute(sql: "UPDATE indexInfo SET id = 'new'") }
        _ = try f.archive()
        #expect(throws: SearchStoreError.replaced) { try old.store.add([SearchDocument(messageID: 99)]) }
        #expect(!SearchStoreError.replaced.description.isEmpty)
    }

    @Test("a search index that isn't a database is replaced")
    func damaged() throws {
        let f = try SearchFixture()
        try f.add("hello")
        let url = SearchArchive.searchURL(nextTo: f.indexURL)
        try Data(String(repeating: "junk ", count: 500).utf8).write(to: url)
        #expect(throws: (any Error).self) { try f.archive() }
        _ = try SearchArchive.open(config: AppConfig(destination: f.root.path), supportDirectory: f.support, emptyingSearch: true)
        #expect(try f.archive().progress() == SearchProgress(indexed: 0, total: 1))
    }
}
