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
        #expect(summary.accounts[0].folders[0].messages == 3, "still shown under its folder")
        #expect(summary.accounts[0].folders[0].deletedOnServer == 1)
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

    /// INBOX with one email, and Old with two.
    func withOldFolder() async throws -> SyncFixture {
        let f = try SyncFixture()
        f.server.addFolder("INBOX")
        f.server.addFolder("Old")
        f.server.append(FakeMailServer.message("inbox@x"), to: "INBOX")
        for n in 1...2 { f.server.append(FakeMailServer.message("old\(n)@x"), to: "Old") }
        _ = try await f.sync()
        return f
    }

    func folder(_ name: String, _ f: SyncFixture) throws -> FolderSummary? {
        try summary(f).accounts[0].folders.first { $0.name == name }
    }

    @Test("a folder deleted on the server stays, marked as gone, and its mail counts as deleted there")
    func deletedFolder() async throws {
        let f = try await withOldFolder()
        f.server.addFolder("Empty")
        _ = try await f.sync()
        f.server.folders.removeAll { $0.name != "INBOX" }
        let report = try await f.sync()
        #expect(report.missingFolders == ["Old"], "an empty folder isn't worth mentioning")
        #expect(report.deletedOnServer == 2)

        let result = try summary(f)
        let old = try #require(try folder("Old", f))
        #expect(old.serverCheck == .notOnServer && old.messages == 2 && old.missingSince != nil)
        #expect(try folder("Empty", f) == nil)
        #expect(result.messages == 3 && result.deletedOnServer == 2)
        #expect(result.accounts[0].missingFolders == 1)
        #expect(result.accounts[0].serverCheck == .matches, "what's left on the server is all backed up")

        let again = try await f.sync()
        #expect(again.missingFolders.isEmpty && again.deletedOnServer == 0, "reported once")
        #expect(try folder("Old", f)?.missingSince == old.missingSince)
    }

    @Test("a folder emptied, backed up, then deleted still shows the emails it held")
    func emptiedThenDeleted() async throws {
        let f = try await withOldFolder()
        for uid in [UInt32(1), 2] { f.server.remove(uid: uid, from: "Old") }
        _ = try await f.sync()
        let emptied = try #require(try folder("Old", f))
        #expect(emptied.messages == 2 && emptied.deletedOnServer == 2)
        #expect(emptied.serverCheck == .matches, "compared without the deleted emails")

        f.server.folders.removeAll { $0.name == "Old" }
        _ = try await f.sync()
        let gone = try #require(try folder("Old", f))
        #expect(gone.messages == 2 && gone.serverCheck == .notOnServer)
        #expect(try summary(f).deletedOnServer == 2)
    }

    @Test("mail moved out before its folder was deleted isn't counted as deleted")
    func movedThenDeleted() async throws {
        let f = try await withOldFolder()
        f.server.move(uid: 1, from: "Old", to: "INBOX")
        f.server.folders.removeAll { $0.name == "Old" }
        _ = try await f.sync()
        #expect(try summary(f).deletedOnServer == 1)
        #expect(try summary(f).messages == 3)
        #expect(try folder("INBOX", f)?.serverCheck == .matches)
    }

    @Test("a folder that comes back is checked again and its mail is no longer deleted", arguments: [false, true])
    func folderReturns(renumbered: Bool) async throws {
        let f = try await withOldFolder()
        let old = f.server.folders[f.server.folderIndex("Old")]
        f.server.folders.removeAll { $0.name == "Old" }
        _ = try await f.sync()
        #expect(try summary(f).deletedOnServer == 2)

        f.server.folders.append(old)
        f.server.remove(uid: 2, from: "Old")
        if renumbered { f.server.renumber("Old") }
        _ = try await f.sync()
        let back = try #require(try folder("Old", f))
        #expect(back.serverCheck == .matches && back.missingSince == nil)
        #expect(back.messages == 2 && back.deletedOnServer == 1)
        #expect(try summary(f).deletedOnServer == 1)
    }

    @Test("a folder left only as a container for other folders counts as gone")
    func containerOnly() async throws {
        let f = try await withOldFolder()
        let index = f.server.folderIndex("Old")
        f.server.folders[index].attributes = ["\\Noselect"]
        _ = try await f.sync()
        #expect(try folder("Old", f)?.serverCheck == .notOnServer)
    }

    @Test("an unticked folder that's still on the server isn't called deleted; an empty folder list is ignored")
    func notGone() async throws {
        let f = try await withOldFolder()
        f.account.excludedFolders = ["Old"]
        _ = try await f.sync()
        #expect(try folder("Old", f)?.serverCheck == .notChecked)
        #expect(try summary(f).deletedOnServer == 0)

        f.server.folders = []
        _ = try await f.sync()
        #expect(try summary(f).deletedOnServer == 0)
        #expect(try folder("INBOX", f)?.serverCheck == .notChecked)
    }

    @Test("a backup cut off after noticing deletions still counts them next time")
    func interruptedAfterDeletion() async throws {
        let f = try await withOldFolder()
        f.server.remove(uid: 1, from: "INBOX")
        f.server.append(FakeMailServer.message("new@x"), to: "Old")
        f.server.dropConnectionAfterBodies = 0
        await #expect(throws: IMAPError.self) { try await f.sync() }
        _ = try await f.sync()
        #expect(try summary(f).deletedOnServer == 1)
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
        #expect(account([.matches, .notOnServer]) == .matches)
        #expect(account([.notOnServer]) == .notOnServer)
        #expect(account([.notOnServer, .notChecked]) == .notChecked)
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
