// SummaryModelTests.swift — the Summary tab: explanations when there is nothing to show, the numbers
// after a backup, and how they read.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class SummaryModelTests: XCTestCase {
    func testExplainsWhyThereIsNoSummary() async throws {
        let sandbox = TestSandbox()
        let model = SummaryModel(environment: sandbox.environment)
        await model.load()
        XCTAssertEqual(model.note, "No backup folder chosen yet.")

        try sandbox.setUpAccountAndDestination()
        await model.load()
        XCTAssertEqual(model.note, "No backups yet.")

        try sandbox.useUnmountedDestination()
        await model.load()
        XCTAssertEqual(model.note, "The backup folder isn't available, so its summary can't be read. Is the drive or NAS share mounted?")
        XCTAssertNil(model.summary)
    }

    func testShowsTheNumbersAfterABackup() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()

        let model = SummaryModel(environment: sandbox.environment)
        await model.load()
        XCTAssertNil(model.note)
        XCTAssertFalse(model.isLoading)
        let summary = try XCTUnwrap(model.summary)
        XCTAssertEqual(summary.messages, 4, "INBOX 3 + Sent 1; Spam is skipped")
        XCTAssertEqual(summary.accounts.map(\.id), [TestSandbox.email])
        XCTAssertEqual(summary.accounts[0].folders.map(\.name), ["INBOX", "Sent"])
        XCTAssertEqual(summary.accounts[0].serverCheck, .matches)
        XCTAssertGreaterThan(try XCTUnwrap(summary.freeBytes), 0)

        // The drive goes away: old numbers are replaced by the explanation.
        try sandbox.useUnmountedDestination()
        await model.load()
        XCTAssertNil(model.summary)
        XCTAssertNotNil(model.note)
    }

    func testWording() {
        XCTAssertEqual(SummaryModel.emails(1), "1 email")
        XCTAssertEqual(SummaryModel.emails(335_771), "\(335_771.formatted()) emails")
        XCTAssertEqual(SummaryModel.describe(.notChecked), "Not checked yet")
        XCTAssertEqual(SummaryModel.describe(.matches), "Matches the server")
        XCTAssertEqual(SummaryModel.describe(.missing(3)), "3 not backed up yet")
        XCTAssertEqual(SummaryModel.describe(.moreThanServer(2)), "2 more than the server")
        XCTAssertEqual(SummaryModel.describe(.serverMayHideMail), "Yahoo may be hiding older mail")
        XCTAssertEqual(SummaryModel.describe(.notOnServer), "No longer on the server")
    }

    /// Backs up everything on the sandbox's server, then loads the Summary tab.
    private func backUpAndLoad(_ sandbox: TestSandbox) async throws -> ArchiveSummary {
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        let model = SummaryModel(environment: sandbox.environment)
        await model.load()
        return try XCTUnwrap(model.summary)
    }

    func testShowsAFolderDeletedOnTheServer() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let before = try await backUpAndLoad(sandbox).accounts[0]
        XCTAssertNil(SummaryModel.missingFolders(before))
        XCTAssertNil(SummaryModel.explain(before), "a match needs no explaining")

        sandbox.server.folders.removeAll { $0.name == "Sent" }
        let summary = try await backUpAndLoad(sandbox)
        let account = summary.accounts[0]
        XCTAssertEqual(summary.messages, 4)
        XCTAssertEqual(summary.deletedOnServer, 1)
        XCTAssertEqual(SummaryModel.missingFolders(account), "1 folder no longer on the server, kept here")
        let sent = try XCTUnwrap(account.folders.first { $0.name == "Sent" })
        XCTAssertEqual(sent.serverCheck, .notOnServer)
        XCTAssertEqual(sent.messages, 1)
        XCTAssertTrue(SummaryModel.explain(sent).hasPrefix("This folder was deleted or renamed on the server. MailReserve noticed on "))
        XCTAssertNil(SummaryModel.kept(sent), "the label already says so")

        // Hiding shortens the list, and says that something is hidden.
        XCTAssertEqual(SummaryModel.folders(account, showMissing: true).map(\.name), ["INBOX", "Sent"])
        XCTAssertEqual(SummaryModel.folders(account, showMissing: false).map(\.name), ["INBOX"])
        XCTAssertEqual(SummaryModel.missingFolders(account, shown: false), "1 folder no longer on the server, kept here (hidden)")
    }

    func testShowsEmailsDeletedFromAFolderThatIsStillThere() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        _ = try await backUpAndLoad(sandbox)
        sandbox.server.folders[0].messages.removeLast()
        let account = try await backUpAndLoad(sandbox).accounts[0]
        let inbox = try XCTUnwrap(account.folders.first { $0.name == "INBOX" })
        XCTAssertEqual(inbox.serverCheck, .matches)
        XCTAssertEqual(SummaryModel.kept(inbox), "1 deleted on the server, kept here")
        XCTAssertTrue(SummaryModel.explain(inbox).hasPrefix("3 backed up, including 1 since deleted on the server. 2 on the server on "))
    }

    func testExplainsWhenTheServerCheckFillsIn() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        _ = try await backUpAndLoad(sandbox)
        // An unticked folder's old check is dropped, which leaves it as an update to this version does.
        var config = try sandbox.environment.configStore.load()
        config.accounts[0].excludedFolders = ["Sent"]
        try sandbox.environment.configStore.save(config)
        let account = try await backUpAndLoad(sandbox).accounts[0]
        XCTAssertEqual(account.serverCheck, .notChecked)
        XCTAssertTrue(try XCTUnwrap(SummaryModel.explain(account)).contains("The result appears after the next backup finishes."))
        let sent = try XCTUnwrap(account.folders.first { $0.name == "Sent" })
        XCTAssertTrue(SummaryModel.explain(sent).hasPrefix("The next backup compares this folder with the server."))

        // Removed accounts have no next backup to wait for.
        config.accounts = []
        try sandbox.environment.configStore.save(config)
        let model = SummaryModel(environment: sandbox.environment)
        await model.load()
        let removed = try XCTUnwrap(model.summary?.accounts.first)
        XCTAssertEqual(SummaryModel.explain(removed), "This account was removed from MailReserve, so it's no longer compared with the server.")
    }
}
