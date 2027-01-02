// SearchSpeedTests.swift — the "results in under a second" promise. Fills an index with made-up
// emails and times the searches that are hardest: words that are in nearly every email.
//
// 3,000 emails by default, so it's quick on every PR. The nightly workflow uses 300,000:
//   MAILRESERVE_SEARCH_MESSAGES=300000 swift test --filter SearchSpeed

import Foundation
import GRDB
import MailReserveTestSupport
import Testing
@testable import MailReserveKit

@Suite("SearchSpeed")
struct SearchSpeedTests {
    static let count = ProcessInfo.processInfo.environment["MAILRESERVE_SEARCH_MESSAGES"].flatMap(Int.init) ?? 3_000
    /// The full-size run has the computer to itself. In the small one, hundreds of other tests run at the same
    /// time and keep Swift's few async threads busy, so an async search can wait seconds for its turn. Its
    /// time then says nothing about searching, and only the results are checked.
    static let runsAlone = ProcessInfo.processInfo.environment["MAILRESERVE_SEARCH_MESSAGES"] != nil

    @Test("every kind of search takes less than a second")
    func speed() async throws {
        let f = try SearchFixture()
        try Self.fill(f.indexURL, count: Self.count)
        let store = try f.archive().store
        // Made up, but sized like real mail: about 700 words each from a vocabulary of 20,000, where
        // (as in real language) a few words are very common and most are rare.
        let vocabulary = (0..<20_000).map { "word\($0)" }
        let start = Date()
        for first in stride(from: 1, through: Self.count, by: 1_000) {
            let ids = Array(first..<min(first + 1_000, Self.count + 1))
            let documents = Self.inParallel(ids) { id in
                var random = SplitMix(state: UInt64(id))  // the same emails every time
                var document = SearchDocument(messageID: Int64(id))
                document.sender = "Sender \(id % 500) <s\(id % 500)@example.com>"
                document.subject = "Subject \(id % 1_000)"
                let words = (0..<700).map { _ in
                    let draw = Double(random.next() >> 11) / Double(1 << 53)
                    return vocabulary[Int(draw * draw * draw * 19_999)]
                }
                document.body = "the " + words.joined(separator: " ")
                return document
            }
            try store.add(documents)
        }
        let size = try FileManager.default.attributesOfItem(atPath: SearchArchive.searchURL(nextTo: f.indexURL).path)[.size] as? Int ?? 0
        print("search speed: indexed \(Self.count) emails in \(Int(Date().timeIntervalSince(start))) s, \(size / 1_000_000) MB")

        let queries: [(String, SearchQuery)] = [
            ("rare word", SearchQuery(text: "word19990")),
            ("word in every email", SearchQuery(text: "the")),
            ("word in every email, best match", SearchQuery(text: "the", sort: .bestMatch)),
            ("two common words", SearchQuery(text: "the word0")),
            ("phrase", SearchQuery(text: "\"the word0\"")),
            ("start of a word", SearchQuery(text: "wor", lastWordMayBeIncomplete: true)),
            ("sender", SearchQuery(sender: "s42@example.com")),
            ("common word in a folder", SearchQuery(text: "the", folder: "Folder 3")),
            ("common word in a year", SearchQuery(text: "the", after: SearchFixture.day("2020-01-01"), before: SearchFixture.day("2021-01-01"))),
            ("folder only", SearchQuery(folder: "Folder 3")),
            ("dates in a folder", SearchQuery(after: SearchFixture.day("2012-01-01"), folder: "Folder 3")),
        ]
        for (name, query) in queries {
            let began = Date()
            let hits = try store.search(query)
            let searched = Date()
            let total = try store.count(query)
            let counted = Date()
            print("search speed: \(name): \(Self.ms(began, searched)) ms, count \(total) in \(Self.ms(searched, counted)) ms")
            #expect(!hits.isEmpty || name == "phrase" || name == "rare word", "\(name) found nothing")
            #expect(searched.timeIntervalSince(began) < 1, "\(name)")
            #expect(counted.timeIntervalSince(searched) < 1, "counting: \(name)")

            // What the app does: every match, then the details of the first page.
            let browser = ArchiveBrowser(root: f.root, index: f.index)
            let listing = Date()
            let ids = try await store.messageIDs(query)
            let page = try browser.messages(ids.prefix(200))
            let listed = Date()
            print("search speed: \(name): in the app \(Self.ms(listing, listed)) ms")
            #expect(ids.count == total && page.count == min(total, 200), "\(name)")
            #expect(!Self.runsAlone || listed.timeIntervalSince(listing) < 1, "in the app: \(name)")
        }

        // Typing on: the slow search is stopped, so the next one doesn't wait for it.
        let slow = Task { try await store.messageIDs(SearchQuery(text: "the word0 word1", sort: .bestMatch)) }
        try await Task.sleep(for: .milliseconds(20))
        let stopped = Date()
        slow.cancel()
        _ = try await store.messageIDs(SearchQuery(text: "word19990"))
        let waited = Date()
        print("search speed: after cancelling a slow search \(Self.ms(stopped, waited)) ms")
        #expect(!Self.runsAlone || waited.timeIntervalSince(stopped) < 0.5)
    }

    private static func inParallel(_ ids: [Int], _ make: @escaping @Sendable (Int) -> SearchDocument) -> [SearchDocument] {
        let results = Recorder<SearchDocument>()
        DispatchQueue.concurrentPerform(iterations: ids.count) { results.append(make(ids[$0])) }
        return results.values.sorted { $0.messageID < $1.messageID }
    }

    private static func ms(_ from: Date, _ to: Date) -> Int { Int(to.timeIntervalSince(from) * 1_000) }

    /// Puts rows straight into index.sqlite in one transaction; one backup-style write each would take minutes.
    private static func fill(_ url: URL, count: Int) throws {
        try DatabaseQueue(path: url.path).write { db in
            for folder in 1...10 {
                try db.execute(sql: "INSERT INTO folder (id, accountID, name) VALUES (?, 'me@yahoo.com', ?)", arguments: [folder, "Folder \(folder)"])
            }
            let message = try db.makeStatement(sql: """
                INSERT INTO message (id, accountID, identity, path, internalDate, size, subject, sender, addedAt)
                VALUES (?, 'me@yahoo.com', ?, ?, ?, 1, 'Subject', 'Sender', ?)
                """)
            let link = try db.makeStatement(sql: "INSERT INTO messageFolder (messageID, folderID, uid) VALUES (?, ?, ?)")
            for id in 1...count {
                // Spread over about 15 years.
                let date = Date(timeIntervalSince1970: 1_262_304_000 + Double((id * 7_919) % 473_000) * 1_000)
                try message.execute(arguments: [id, "mid:\(id)@x", "me/\(id).eml", date, date])
                try link.execute(arguments: [id, id % 10 + 1, id])
            }
        }
    }
}

/// A small random number generator that gives the same numbers every time.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
