// HistoryModelTests.swift — the History tab: recent backups newest first, explanations when there
// are none, and the scheduler's activity log newest first.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class HistoryModelTests: XCTestCase {
    func testExplainsWhyThereIsNoHistory() async throws {
        let sandbox = TestSandbox()
        let history = HistoryModel(environment: sandbox.environment)
        await history.load()
        XCTAssertEqual(history.note, "No backup folder chosen yet.")

        try sandbox.setUpAccountAndDestination()
        await history.load()
        XCTAssertEqual(history.note, "No backups yet.")

        try sandbox.useUnmountedDestination()
        await history.load()
        XCTAssertEqual(history.note, "The backup folder isn't available, so its history can't be read. Is the drive or NAS share mounted?")
        XCTAssertTrue(history.runs.isEmpty)
    }

    func testListsBackupsAndActivityNewestFirst() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        sandbox.server.folders[0].messages.append(DemoMailServer.message(number: 99))
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        sandbox.environment.activityLog.write("first", at: Date(timeIntervalSince1970: 0))
        sandbox.environment.activityLog.write("second", at: Date(timeIntervalSince1970: 60))

        let history = HistoryModel(environment: sandbox.environment)
        await history.load()
        XCTAssertNil(history.note)
        XCTAssertEqual(history.runs.map(\.run.messagesAdded), [1, 4])
        XCTAssertEqual(history.activity.count, 2)
        XCTAssertTrue(history.activity[0].hasSuffix("second"))
        XCTAssertFalse(history.isLoading)
    }
}
