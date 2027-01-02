// SearchTests.swift — indexing emails for search and finding them again: filters, odd input, and
// carrying on after interruptions. Every email here is made up.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

/// An archive on disk with its index, filled by hand.
final class SearchFixture {
    let home = try! TemporaryDirectory()
    let index: IndexStore
    let indexURL: URL
    private var nextUID: Int64 = 1

    var root: URL { home.url.appendingPathComponent("archive", isDirectory: true) }
    var support: URL { home.url.appendingPathComponent("support", isDirectory: true) }

    init() throws {
        let root = home.url.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        indexURL = try ArchiveMarker.openOrCreate(at: root).indexURL(supportDirectory: home.url.appendingPathComponent("support"))
        index = try IndexStore(url: indexURL)
        try index.ensureAccount("me@yahoo.com", provider: .yahoo)
        try index.ensureAccount("me@gmail.com", provider: .gmail)
    }

    static func day(_ text: String) -> Date { ISO8601DateFormatter().date(from: "\(text)T12:00:00Z")! }

    /// Saves an email the way a backup would; returns its number.
    @discardableResult
    func add(
        _ body: String, subject: String = "Hello", from: String = "Ann <ann@example.com>", to: String = "me@yahoo.com",
        date: String = "2025-01-02", account: String = "me@yahoo.com", folder: String = "INBOX", labels: [String] = [],
        extraHeaders: String = "", writeFile: Bool = true
    ) throws -> Int64 {
        let raw = Data("From: \(from)\nTo: \(to)\nSubject: \(subject)\n\(extraHeaders)\n\(body)".utf8)
        let path = "\(account)/\(nextUID).eml"
        if writeFile {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try raw.write(to: url)
        }
        let state = try index.folder(accountID: account, name: folder) ?? index.saveFolder(FolderState(accountID: account, name: folder))
        let record = MessageRecord(
            accountID: account, identity: .messageID("\(nextUID)@x"), path: path, internalDate: Self.day(date),
            size: Int64(raw.count), subject: subject, sender: from
        )
        defer { nextUID += 1 }
        let folderID = try #require(state.id)
        return try #require(try index.addMessage(record, folderID: folderID, uid: nextUID, labels: labels).id)
    }

    func archive() throws -> SearchArchive {
        let result = try SearchArchive.open(config: AppConfig(destination: root.path), supportDirectory: support)
        guard case .ready(let archive) = result else { throw CocoaError(.fileNoSuchFile) }
        return archive
    }

    @discardableResult
    func indexAll() async throws -> SearchIndexer.Outcome { try await SearchIndexer(archive: archive()).run() }

    func search(_ query: SearchQuery) throws -> [Int64] { try archive().store.search(query).map(\.id) }
}

@Suite("Searching")
struct SearchingTests {
    @Test("words, phrases, accents and fields")
    func words() async throws {
        let f = try SearchFixture()
        let invoice = try f.add("Your order number is A-123.", subject: "Invoice", from: "Delta Air <billing@delta.com>", date: "2025-03-01")
        let other = try f.add("The number of the order", subject: "Café", from: "Bob <bob@example.com>", to: "delta@example.com", date: "2025-02-01")
        #expect(try await f.indexAll() == .finished)

        #expect(try f.search(SearchQuery(text: "order NUMBER")) == [invoice, other], "newest first, capitals don't matter")
        #expect(try f.search(SearchQuery(text: "\"order number\"")) == [invoice])
        #expect(try f.search(SearchQuery(text: "“order number”")) == [invoice], "curly quotes")
        #expect(try f.search(SearchQuery(text: "cafe")) == [other], "accents don't matter")
        #expect(try f.search(SearchQuery(text: "delta")) == [invoice, other])
        #expect(try f.search(SearchQuery(sender: "delta")) == [invoice])
        #expect(try f.search(SearchQuery(sender: "billing@delta.com")) == [invoice])
        #expect(try f.search(SearchQuery(recipient: "delta")) == [other])
        #expect(try f.search(SearchQuery(text: "order", sender: "bob", subject: "café")) == [other])
        #expect(try f.search(SearchQuery(text: "order missingword")).isEmpty)
        #expect(try f.search(SearchQuery(text: "invo")).isEmpty)
        #expect(try f.search(SearchQuery(text: "order invo", lastWordMayBeIncomplete: true)) == [invoice])
        #expect(try Set(f.search(SearchQuery(text: "order", sort: .bestMatch))) == [invoice, other])
    }

    @Test("dates, account, folder, label and attachments")
    func filters() async throws {
        let f = try SearchFixture()
        let old = try f.add("x", date: "2024-06-01", folder: "Old Mail")
        let gmail = try f.add("x", date: "2025-06-01", account: "me@gmail.com", folder: "All Mail", labels: ["Receipts"])
        let file = try f.add("--b\n\nx\n--b\nContent-Type: application/pdf; name=bill.pdf\n\nx\n--b--", date: "2026-06-01",
                             extraHeaders: "Content-Type: multipart/mixed; boundary=b\n")
        try await f.indexAll()

        #expect(try f.search(SearchQuery()) == [file, gmail, old])
        #expect(try f.search(SearchQuery(after: SearchFixture.day("2025-06-01"))) == [file, gmail], "after includes the moment itself")
        #expect(try f.search(SearchQuery(before: SearchFixture.day("2025-06-01"))) == [old], "before doesn't")
        #expect(try f.search(SearchQuery(text: "x", accountID: "me@gmail.com")) == [gmail])
        #expect(try f.search(SearchQuery(text: "x", folder: "old mail")) == [old])
        #expect(try f.search(SearchQuery(folder: "receipts")) == [gmail])
        #expect(try f.search(SearchQuery(hasAttachment: true)) == [file])
        #expect(try f.search(SearchQuery(hasAttachment: false)) == [gmail, old])
        #expect(try f.search(SearchQuery(text: "bill.pdf")) == [file], "attachment names are searchable")

        let store = try f.archive().store
        #expect(try store.count(SearchQuery(text: "x")) == 3)
        #expect(try store.search(SearchQuery(text: "x"), limit: 1, offset: 1).map(\.id) == [gmail])
    }

    @Test("all matches as numbers, in the same order as the search itself")
    func messageIDs() async throws {
        let f = try SearchFixture()
        for day in ["2025-01-02", "2025-01-04", "2025-01-03"] { try f.add("invoice", from: "Delta <d@example.com>", date: day) }
        try f.add("invoice invoice invoice", subject: "invoice", date: "2024-01-01")
        try f.add("nothing", date: "2025-01-05")
        try await f.indexAll()
        let store = try f.archive().store
        for query in [
            SearchQuery(text: "invoice"), SearchQuery(text: "invoice", sort: .bestMatch), SearchQuery(folder: "INBOX", sort: .bestMatch),
            SearchQuery(text: "***"), SearchQuery(sender: "delt", lastWordMayBeIncomplete: true),
        ] {
            #expect(try await store.messageIDs(query) == store.search(query).map(\.id))
        }
        #expect(try await store.messageIDs(SearchQuery(text: "invoice")).count == 4)
        #expect(try await store.messageIDs(SearchQuery(text: "invoice", sort: .bestMatch)).first == 4)
        #expect(try await store.messageIDs(SearchQuery(sender: "delt", lastWordMayBeIncomplete: true)).count == 3)
        #expect(try await store.messageIDs(SearchQuery(sender: "delt")).isEmpty)

        // A cancelled search ends with an error, and the next one works.
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.messageIDs(SearchQuery(text: "invoice"))
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await store.messageIDs(SearchQuery(text: "invoice")).count == 4)
    }

    @Test("mail deleted on the server is found in the folder it was in")
    func deletedMail() async throws {
        let f = try SearchFixture()
        let id = try f.add("x", folder: "Gone")
        let folder = try #require(try f.index.folder(accountID: "me@yahoo.com", name: "Gone")?.id)
        try f.index.unlinkUIDs([1], folderID: folder)
        try f.index.flagDeletedOnServer(accountID: "me@yahoo.com")
        try await f.indexAll()
        let hit = try #require(try f.archive().store.search(SearchQuery(folder: "Gone")).first)
        #expect(hit.id == id && hit.deletedOnServer)
    }

    @Test("anything can be typed without an error", arguments: [
        "\"", "\"\"", "*", "AND", "OR NOT", "a AND", "(", "x:y", "subject:", "{a b}", "^a", "-a", "NEAR(a b)", "'; DROP TABLE document; --",
        "a\0b", "\"unclosed phrase", "👩‍💻", "日本語", "%_", "\\", "+", "a\"b\"c", " \n\t ",
    ])
    func oddText(_ text: String) async throws {
        let f = try SearchFixture()
        try f.add("hello")
        try await f.indexAll()
        let store = try f.archive().store
        for incomplete in [false, true] {
            for query in [SearchQuery(text: text, lastWordMayBeIncomplete: incomplete), SearchQuery(sender: text, recipient: text, subject: text)] {
                _ = try store.search(query)
                _ = try store.count(query)
            }
        }
        #expect(try store.search(SearchQuery(text: "hello")).count == 1)
    }

    @Test("text with nothing to search for finds nothing, rather than everything")
    func punctuationOnly() async throws {
        let f = try SearchFixture()
        try f.add("hello")
        try await f.indexAll()
        #expect(try f.search(SearchQuery(text: "***")).isEmpty)
        #expect(try f.search(SearchQuery(text: "hello ***")).count == 1)
        #expect(try f.search(SearchQuery(text: "  ")).count == 1)
    }

    @Test("the preview is one short line")
    func preview() {
        #expect(SearchStore.preview("  Hello\n\n there \t you ") == "Hello there you")
        #expect(SearchStore.preview(String(repeating: "word ", count: 500)).count == SearchStore.previewLength)
    }
}

@Suite("Search indexer")
struct SearchIndexerTests {
    @Test("indexes only what's missing, newest first, in batches")
    func catchesUp() async throws {
        let f = try SearchFixture()
        for day in 1...7 { try f.add("common word\(day)", date: "2025-01-0\(day)") }
        var indexer = SearchIndexer(archive: try f.archive())
        indexer.batchSize = 3
        #expect(try indexer.pending() == [7, 6, 5, 4, 3, 2, 1])
        let steps = Recorder<SearchProgress>()
        #expect(try await indexer.run { steps.append($0) } == .finished)
        #expect(steps.values.map(\.indexed) == [0, 3, 6, 7])

        let new = try f.add("common new")
        #expect(try indexer.pending() == [new])
        #expect(try await indexer.run() == .finished)
        #expect(try f.search(SearchQuery(text: "common")).count == 8)
    }

    @Test("stopping partway keeps what's done; the next run has no gaps or doubles")
    func stopAndResume() async throws {
        let f = try SearchFixture()
        for _ in 1...20 { try f.add("common") }
        var indexer = SearchIndexer(archive: try f.archive())
        indexer.batchSize = 2
        let limited = indexer
        let task = Task {
            try await limited.run { progress in
                if progress.indexed >= 6 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(try await task.value == .stopped)
        let done = try f.archive().store.indexedCount()
        #expect(done >= 6 && done < 20)
        #expect(try await f.indexAll() == .finished)
        #expect(try f.archive().store.count(SearchQuery(text: "common")) == 20)
        #expect(try f.archive().store.indexedCount() == 20)
    }

    @Test("two indexers at once don't add anything twice")
    func twoAtOnce() async throws {
        let f = try SearchFixture()
        for _ in 1...60 { try f.add("common") }
        let (one, two) = (SearchIndexer(archive: try f.archive()), SearchIndexer(archive: try f.archive()))
        async let first = one.run()
        async let second = two.run()
        #expect(try await [first, second] == [.finished, .finished])
        #expect(try f.archive().store.count(SearchQuery(text: "common")) == 60)
    }

    @Test("makes way for a running backup, here or on another Mac, but not for a stale lock")
    func backupRunning() async throws {
        let f = try SearchFixture()
        try f.add("x")
        let lock = try ArchiveLock.acquire(at: f.root)
        #expect(try await f.indexAll() == .backupRunning)
        #expect(try f.archive().store.indexedCount() == 0)
        lock.release()

        let url = f.root.appendingPathComponent(ArchiveLock.fileName)
        func lockFile(host: String, pid: Int32, at date: Date) throws {
            let text = #"{"pid":\#(pid),"host":"\#(host)","startedAt":"\#(ISO8601DateFormatter().string(from: date))"}"#
            try Data(text.utf8).write(to: url)
        }
        try lockFile(host: "other-mac", pid: 1, at: Date())
        #expect(try await f.indexAll() == .backupRunning)
        try lockFile(host: "other-mac", pid: 1, at: Date(timeIntervalSinceNow: -13 * 3600))
        #expect(try await f.indexAll() == .finished)
        #expect(FileManager.default.fileExists(atPath: url.path), "only looks; never removes a lock")
    }

    @Test("a missing file is noted, tried a few times, and doesn't hold up the rest")
    func missingFile() async throws {
        let f = try SearchFixture()
        let lost = try f.add("lost", writeFile: false)
        try f.add("fine")
        let indexer = SearchIndexer(archive: try f.archive())
        for attempt in 1...SearchStore.maxAttempts {
            #expect(try indexer.pending().contains(lost), "attempt \(attempt)")
            #expect(try await indexer.run() == .finished)
        }
        #expect(try indexer.pending().isEmpty)
        #expect(try indexer.archive.store.failures().keys.map { $0 } == [lost])
        #expect(try indexer.archive.progress() == SearchProgress(indexed: 1, total: 2))
    }

    @Test("a file that comes back is indexed")
    func fileReturns() async throws {
        let f = try SearchFixture()
        let id = try f.add("returned", writeFile: false)
        try await f.indexAll()
        let url = f.root.appendingPathComponent(try #require(try f.index.messages(ids: [id]).first).path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("\nreturned".utf8).write(to: url)
        try await f.indexAll()
        #expect(try f.search(SearchQuery(text: "returned")) == [id])
        #expect(try f.archive().store.failures().isEmpty)
    }

    @Test("when the whole archive goes away, no email is blamed for it")
    func archiveGone() async throws {
        let f = try SearchFixture()
        try f.add("x")
        let indexer = SearchIndexer(archive: try f.archive())
        let away = f.home.url.appendingPathComponent("away")
        try FileManager.default.moveItem(at: f.root, to: away)
        #expect(try await indexer.run() == .archiveUnavailable)
        #expect(try indexer.archive.store.failures().isEmpty)
        try FileManager.default.moveItem(at: away, to: f.root)
        #expect(try await indexer.run() == .finished)
        #expect(try f.search(SearchQuery(text: "x")).count == 1)
    }

    @Test("emails bigger than the memory limit are still read")
    func memoryLimit() async throws {
        let f = try SearchFixture()
        for _ in 1...5 { try f.add(String(repeating: "word ", count: 100)) }
        var indexer = SearchIndexer(archive: try f.archive())
        indexer.bytesInFlight = 10
        #expect(try await indexer.run() == .finished)
        #expect(try f.search(SearchQuery(text: "word")).count == 5)
    }

    @Test("a rebuilt index.sqlite empties search, because its message numbers changed")
    func rebuiltIndex() async throws {
        let f = try SearchFixture()
        try f.add("x")
        try await f.indexAll()
        #expect(try f.archive().store.indexedCount() == 1, "reopening keeps it")
        let store = try SearchStore(url: SearchArchive.searchURL(nextTo: f.indexURL), indexURL: f.indexURL, index: IndexStore.inMemory())
        #expect(try store.indexedCount() == 0)
        #expect(try store.search(SearchQuery(text: "x")).isEmpty)
    }

    @Test("indexing doesn't hold up a backup writing to index.sqlite")
    func doesNotLockTheIndex() throws {
        let f = try SearchFixture()
        let store = try f.archive().store
        // In the middle of a big search write, a backup records a message.
        var documents = (1...3_000).map { SearchDocument(messageID: $0) }
        for position in documents.indices { documents[position].body = String(repeating: "word\(position) ", count: 200) }
        let finished = Recorder<Date>()
        let group = DispatchGroup()
        let batch = documents
        DispatchQueue.global().async(group: group) {
            try? store.add(batch)
            finished.append(Date())
        }
        var added = 0
        while finished.values.isEmpty {
            try f.add("x")
            added += 1
        }
        group.wait()
        #expect(added > 1)
    }

    @Test("nothing to open before there's a backup folder, an archive or an index")
    func notReady() throws {
        let home = try TemporaryDirectory()
        func open(_ path: String?) throws -> SearchArchive.Result {
            try SearchArchive.open(config: AppConfig(destination: path), supportDirectory: home.url)
        }
        guard case .noDestination = try open(nil) else { Issue.record("expected noDestination"); return }
        guard case .destinationUnavailable = try open("/Volumes/nope-\(UUID().uuidString)") else { Issue.record("expected unavailable"); return }
        guard case .noBackups = try open(home.url.path) else { Issue.record("expected noBackups"); return }
        _ = try ArchiveMarker.openOrCreate(at: home.url)
        guard case .noBackups = try open(home.url.path) else { Issue.record("expected noBackups"); return }
    }
}
