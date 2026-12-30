// ArchiveSummaryTests.swift — the numbers behind the Summary tab: totals, folders, years, deleted but
// kept mail, and the comparison with the server, including after interruptions and refusals.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("ArchiveSummary")
struct ArchiveSummaryTests {
    let day = Date(timeIntervalSince1970: 1_735_855_389)  // 2 Jan 2025

    func summary(_ f: SyncFixture, accounts: [AccountConfig]? = nil) throws -> ArchiveSummary {
        var config = AppConfig()
        config.accounts = accounts ?? [f.account]
        return ArchiveSummary(totals: try f.index.totals(), config: config, freeBytes: nil)
    }

    @Test("counts each email once, sizes, dates, folders by size and years without gaps")
    func totals() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Old")
        let raws = (1...3).map { FakeMailServer.message("m\($0)@x") }
        f.server.append(raws[0], to: "INBOX", date: day)
        f.server.append(raws[1], to: "Old", date: day.addingTimeInterval(-2 * 366 * 86_400))
        f.server.append(raws[2], to: "Old", date: day)
        f.server.append(raws[0], to: "Old", date: day)  // the same email in a second folder
        _ = try await f.sync()

        let summary = try summary(f)
        let account = try #require(summary.accounts.first)
        #expect(summary.messages == 3 && account.messages == 3)
        #expect(summary.bytes == Int64(raws.reduce(0) { $0 + $1.count }))
        #expect(account.newest == day)
        #expect(account.folders.map(\.name) == ["Old", "INBOX"])
        #expect(account.folders.map(\.messages) == [3, 1])
        #expect(account.serverCheck == .matches)
        #expect(summary.years.map(\.year) == [2023, 2024, 2025])
        #expect(summary.years.map(\.messages) == [1, 0, 2])
    }

    @Test("mail deleted on the server is still counted, and shown as kept")
    func deletedButKept() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        for n in 1...3 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        _ = try await f.sync()
        f.server.remove(uid: 2, from: "INBOX")
        _ = try await f.sync()

        let summary = try summary(f)
        #expect(summary.messages == 3)
        #expect(summary.deletedOnServer == 1)
        #expect(summary.accounts[0].folders[0].messages == 2)
        #expect(summary.accounts[0].serverCheck == .matches)
    }

    @Test("an interrupted backup shows what's missing; finishing it makes it match")
    func interrupted() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        for n in 1...5 { f.server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        f.server.dropConnectionAfterBodies = 2
        await #expect(throws: IMAPError.self) { try await f.sync() }
        #expect(try summary(f).accounts[0].serverCheck == .missing(3))
        _ = try await f.sync()
        #expect(try summary(f).accounts[0].serverCheck == .matches)
    }

    @Test("a folder that's gone, excluded or refused is not checked, rather than showing an old result")
    func staleCounts() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Trips")
        for folder in ["INBOX", "Trips"] { f.server.append(FakeMailServer.message("\(folder)@x"), to: folder) }
        _ = try await f.sync()
        #expect(try summary(f).accounts[0].serverCheck == .matches)

        f.account.excludedFolders = ["Trips"]
        _ = try await f.sync()
        let account = try summary(f).accounts[0]
        #expect(account.folders.first { $0.name == "Trips" }?.serverCheck == .notChecked)
        #expect(account.folders.first { $0.name == "INBOX" }?.serverCheck == .matches)
        #expect(account.serverCheck == .notChecked, "doesn't claim the whole account matches")

        f.account.excludedFolders = []
        _ = try await f.sync()
        #expect(try summary(f).accounts[0].serverCheck == .matches)
        f.server.folders.removeAll { $0.name == "Trips" }
        _ = try await f.engine.sync(account: f.account, session: RefusingSession(server: f.server, refuse: "Trips"))
        #expect(try summary(f).accounts[0].folders.first { $0.name == "Trips" }?.serverCheck == .notChecked)
    }

    @Test("comparing with the server's count")
    func compare() {
        #expect(ServerCheck.compare(messages: 5, serverCount: nil, provider: .yahoo) == .notChecked)
        #expect(ServerCheck.compare(messages: 5, serverCount: 5, provider: .yahoo) == .matches)
        #expect(ServerCheck.compare(messages: 5, serverCount: 7, provider: .yahoo) == .missing(2))
        #expect(ServerCheck.compare(messages: 7, serverCount: 5, provider: .yahoo) == .moreThanServer(2))
        #expect(ServerCheck.compare(messages: 12_000, serverCount: 10_000, provider: .yahoo) == .serverMayHideMail)
        #expect(ServerCheck.compare(messages: 10_000, serverCount: 10_000, provider: .gmail) == .matches)
        #expect(ServerCheck.compare(messages: 9_000, serverCount: 10_000, provider: .yahoo) == .missing(1_000))
    }

    @Test("the account shows its most serious folder")
    func mostSerious() {
        func account(_ checks: [ServerCheck]) -> ServerCheck {
            let folders = checks.enumerated().map { FolderSummary(name: "\($0)", messages: 1, serverCheck: $1) }
            return AccountSummary(id: "a", isBackedUp: true, messages: 1, bytes: 1, deletedOnServer: 0, folders: folders).serverCheck
        }
        #expect(account([]) == .notChecked)
        #expect(account([.matches, .missing(2), .serverMayHideMail, .missing(1)]) == .missing(3))
        #expect(account([.matches, .moreThanServer(4), .serverMayHideMail]) == .serverMayHideMail)
        #expect(account([.matches, .moreThanServer(4), .notChecked]) == .moreThanServer(4))
    }

    @Test("a new account shows zero; a removed one keeps its mail and says so")
    func configuredAndRemoved() async throws {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.append(FakeMailServer.message("a@x"), to: "INBOX")
        _ = try await f.sync()
        let summary = try summary(f, accounts: [AccountConfig(email: "new@gmail.com", provider: .gmail)])
        #expect(summary.accounts.map(\.id) == ["me@yahoo.com", "new@gmail.com"])
        #expect(summary.accounts.map(\.isBackedUp) == [false, true])
        #expect(summary.accounts.map(\.messages) == [1, 0])
        #expect(summary.accounts[1].serverCheck == .notChecked)
    }

    @Test("loading explains when there is nothing to show, and reads free space when there is")
    func load() throws {
        let home = try TemporaryDirectory()
        let support = home.url.appendingPathComponent("support")
        let archive = home.url.appendingPathComponent("archive")
        #expect(try ArchiveSummary.load(config: AppConfig(), supportDirectory: support) == .noDestination)
        let config = AppConfig(destination: archive.path)
        #expect(try ArchiveSummary.load(config: config, supportDirectory: support) == .destinationUnavailable)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        #expect(try ArchiveSummary.load(config: config, supportDirectory: support) == .noBackups, "not an archive yet")
        let marker = try ArchiveMarker.openOrCreate(at: archive)
        #expect(try ArchiveSummary.load(config: config, supportDirectory: support) == .noBackups, "no index yet")
        #expect(!FileManager.default.fileExists(atPath: marker.indexURL(supportDirectory: support).path), "reading doesn't create an index")

        let index = try IndexStore(url: marker.indexURL(supportDirectory: support))
        #expect(try ArchiveSummary.load(config: config, supportDirectory: support) == .noBackups, "no run yet")
        _ = try index.startRun()
        guard case .summary(let summary) = try ArchiveSummary.load(config: config, supportDirectory: support) else {
            Issue.record("expected a summary")
            return
        }
        #expect(summary.messages == 0 && summary.years.isEmpty)
        #expect(summary.lastRun?.status == .running)
        #expect((summary.freeBytes ?? 0) > 0)
    }
}
