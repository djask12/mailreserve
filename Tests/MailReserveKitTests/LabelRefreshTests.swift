// LabelRefreshTests.swift — Gmail labels changed on mail that's already archived (CONDSTORE):
// picked up incrementally without downloading, a one-time full refresh for older archives, refused
// refreshes retried, and no refresh where it can't or needn't happen.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("Gmail label refresh")
struct LabelRefreshTests {
    /// A Gmail fixture whose All Mail holds `count` messages labelled \Inbox, already backed up once.
    private func archivedGmail(_ count: Int) async throws -> SyncFixture {
        let f = try SyncFixture(provider: .gmail, gmail: true)
        f.server.addFolder("[Gmail]/All Mail", attributes: ["\\All"])
        for n in 1...count {
            f.server.append(FakeMailServer.message("m\(n)@x"), to: "[Gmail]/All Mail", gmailID: UInt64(100 + n), labels: ["\\Inbox"])
        }
        let first = try await f.sync()
        #expect(first.added == count)
        #expect(f.server.labelRequests.isEmpty, "nothing was archived before this run, so nothing to refresh")
        f.server.clearDownloads()
        return f
    }

    private func labels(_ f: SyncFixture, gmailID: UInt64) throws -> [String] {
        let message = try #require(try f.index.message(accountID: f.account.id, identity: .gmail(gmailID)))
        return try f.index.labels(messageID: try #require(message.id))
    }

    private func storedModSeq(_ f: SyncFixture) throws -> Int64? {
        try f.index.folder(accountID: f.account.id, name: "[Gmail]/All Mail")?.highestModSeq
    }

    @Test("relabelled mail is updated from CHANGEDSINCE, without downloading anything")
    func incremental() async throws {
        let f = try await archivedGmail(3)
        let afterFirst = try #require(try storedModSeq(f))
        #expect(UInt64(afterFirst) == f.server.highestModSeq)

        f.server.setLabels(["\\Inbox", "Receipts"], uid: 2, in: "[Gmail]/All Mail")
        f.server.touch(uid: 3, in: "[Gmail]/All Mail")  // read/unread change: comes back, but labels are the same
        let report = try await f.sync()

        #expect(report.labelsUpdated == 1)
        #expect(report.added == 0)
        #expect(f.server.downloadedUIDs.isEmpty)
        #expect(f.server.labelRequests == [.init(range: 1...3, changedSince: UInt64(afterFirst))])
        #expect(try labels(f, gmailID: 102) == ["Receipts", "\\Inbox"])
        #expect(try labels(f, gmailID: 101) == ["\\Inbox"])
        #expect(try storedModSeq(f).map(UInt64.init) == f.server.highestModSeq)

        // Nothing changed since: no refresh at all.
        let again = try await f.sync()
        #expect(again.labelsUpdated == 0)
        #expect(f.server.labelRequests.count == 1)
    }

    @Test("new mail in the same run is labelled when it's saved; only older mail is refreshed")
    func newMailNotRefreshed() async throws {
        let f = try await archivedGmail(2)
        f.server.setLabels([], uid: 1, in: "[Gmail]/All Mail")  // archived out of the inbox
        f.server.append(FakeMailServer.message("m3@x"), to: "[Gmail]/All Mail", gmailID: 103, labels: ["\\Starred"])

        let report = try await f.sync()
        #expect(report.added == 1)
        #expect(report.labelsUpdated == 1)
        #expect(f.server.labelRequests.map(\.range) == [1...2])
        #expect(try labels(f, gmailID: 101).isEmpty)
        #expect(try labels(f, gmailID: 103) == ["\\Starred"])
    }

    @Test("an archive made before labels were tracked gets one full refresh, in batches")
    func fullRefreshOnce() async throws {
        let f = try await archivedGmail(5)
        // Simulate an index from before schema v2: no stored HIGHESTMODSEQ.
        var state = try #require(try f.index.folder(accountID: f.account.id, name: "[Gmail]/All Mail"))
        state.highestModSeq = nil
        try f.index.saveFolder(state)
        f.server.setLabels(["Travel"], uid: 4, in: "[Gmail]/All Mail")

        var engine = f.engine
        engine.labelBatchSize = 2
        let report = try await FakeIMAPService(server: f.server).withSession { session in
            try await engine.sync(account: f.account, session: session)
        }

        #expect(report.labelsUpdated == 1)
        #expect(f.server.labelRequests == [
            .init(range: 1...2, changedSince: nil), .init(range: 3...4, changedSince: nil), .init(range: 5...5, changedSince: nil),
        ])
        #expect(try labels(f, gmailID: 104) == ["Travel"])
        #expect(try storedModSeq(f) != nil, "later runs are incremental")
    }

    @Test("a refused refresh is a warning, and the next run asks again")
    func refused() async throws {
        let f = try await archivedGmail(2)
        let before = try storedModSeq(f)
        f.server.setLabels(["Work"], uid: 1, in: "[Gmail]/All Mail")
        f.server.refuseLabelRefresh = true

        let refused = try await f.sync()
        #expect(refused.labelsUpdated == 0)
        #expect(refused.errors.isEmpty)
        #expect(refused.warnings.contains { $0.contains("Couldn't refresh Gmail labels") })
        #expect(try storedModSeq(f) == before, "not advanced, so the change isn't lost")

        f.server.refuseLabelRefresh = false
        let retried = try await f.sync()
        #expect(retried.labelsUpdated == 1)
        #expect(try labels(f, gmailID: 101) == ["Work"])
    }

    @Test("a renumbered folder isn't refreshed: re-linking already records current labels")
    func renumbered() async throws {
        let f = try await archivedGmail(2)
        f.server.renumber("[Gmail]/All Mail")
        let renumberedUID = f.server.folders[0].messages[0].uid
        f.server.setLabels(["Moved"], uid: renumberedUID, in: "[Gmail]/All Mail")

        let report = try await f.sync()
        #expect(report.folders.first?.uidValidityReset == true)
        #expect(f.server.labelRequests.isEmpty)
        #expect(try labels(f, gmailID: 101) == ["Moved"])
        #expect(try storedModSeq(f).map(UInt64.init) == f.server.highestModSeq)
    }

    @Test("no refresh without Gmail, or without CONDSTORE")
    func notApplicable() async throws {
        // Yahoo-style server that happens to support CONDSTORE: no Gmail labels to refresh.
        let yahoo = try SyncFixture()
        yahoo.server.capabilities.insert("CONDSTORE")
        yahoo.server.addFolder("INBOX")
        yahoo.server.append(FakeMailServer.message("y1@x"), to: "INBOX")
        _ = try await yahoo.sync()
        yahoo.server.touch(uid: 1, in: "INBOX")
        _ = try await yahoo.sync()
        #expect(yahoo.server.labelRequests.isEmpty)

        // Gmail without CONDSTORE (no HIGHESTMODSEQ): nothing to compare against, so no refresh.
        let f = try SyncFixture(provider: .gmail, gmail: true)
        f.server.capabilities.remove("CONDSTORE")
        f.server.addFolder("[Gmail]/All Mail", attributes: ["\\All"])
        f.server.append(FakeMailServer.message("g1@x"), to: "[Gmail]/All Mail", gmailID: 1)
        _ = try await f.sync()
        f.server.setLabels(["Later"], uid: 1, in: "[Gmail]/All Mail")
        #expect(try await f.sync().labelsUpdated == 0)
        #expect(f.server.labelRequests.isEmpty)
        #expect(try storedModSeq(f) == nil)
    }
}
