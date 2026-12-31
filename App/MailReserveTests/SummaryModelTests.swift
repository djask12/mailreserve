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
    }
}
