// BackupCoordinatorTests.swift — running backups from the app: one at a time, Stop, how each result
// is summarised, and what is recorded for the schedule (schedule-state.json and activity.log).

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class BackupCoordinatorTests: XCTestCase {
    func testManualBackupArchivesMailAndRecordsIt() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        var finished: [BackupCoordinator.Finished] = []
        coordinator.onFinish = { finished.append($0) }

        XCTAssertTrue(coordinator.start(.manual))
        XCTAssertTrue(coordinator.isRunning)
        await coordinator.waitUntilFinished()

        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed)
        XCTAssertEqual(coordinator.lastFinished?.summary, "4 new messages", "INBOX 3 + Sent 1; Spam is skipped")
        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(sandbox.emlFiles().count, 4)
        let state = sandbox.environment.scheduleStateStore.load()
        XCTAssertEqual(state.lastOutcome, .completed)
        XCTAssertNotNil(state.lastCompletedAt)
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(10).isEmpty, "manual backups aren't in the scheduler log")
    }

    func testOneBackupAtATimeAndStopKeepsWhatWasSaved() async throws {
        let sandbox = TestSandbox(inboxCount: 300)
        sandbox.server.delayPerMessage = .milliseconds(2)
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)

        XCTAssertTrue(coordinator.start(.manual))
        XCTAssertFalse(coordinator.start(.manual), "a second backup can't start while one runs")
        // Wait for the first batch of 100 to be saved ("INBOX: 100 of 300 new"), then press Stop.
        // Not just " of ": the folder line "INBOX (folder 1 of 3)" comes first and contains it too.
        for _ in 0..<1000 where !(coordinator.running?.status.hasPrefix("INBOX: ") ?? false) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(coordinator.running?.status.hasPrefix("INBOX: "), true)
        coordinator.stop()
        XCTAssertEqual(coordinator.running?.isStopping, true)
        XCTAssertEqual(coordinator.running?.status, "Stopping after the current batch...")
        await coordinator.waitUntilFinished()

        XCTAssertEqual(coordinator.lastFinished?.outcome, .stopped)
        XCTAssertTrue(coordinator.lastFinished?.summary.hasPrefix("Stopped after") ?? false)
        XCTAssertGreaterThanOrEqual(sandbox.emlFiles().count, 100)
        XCTAssertLessThan(sandbox.emlFiles().count, 301)
        XCTAssertEqual(sandbox.environment.scheduleStateStore.load().lastOutcome, .stopped)

        // The next backup finishes the job without duplicates.
        sandbox.server.delayPerMessage = .zero
        XCTAssertTrue(coordinator.start(.manual))
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed)
        XCTAssertEqual(sandbox.emlFiles().count, 301)
    }

    func testStopBeforeTheBackupBeginsStillStops() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        coordinator.stop()
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .stopped)
    }

    func testScheduledSkipIsLoggedOncePerSlot() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        try sandbox.useUnmountedDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let night = Date(timeIntervalSince1970: 1_800_000_000)

        for _ in 1...3 {
            coordinator.start(.scheduled(slot: night))
            await coordinator.waitUntilFinished()
        }
        XCTAssertEqual(coordinator.lastFinished?.outcome, .skipped)
        XCTAssertEqual(coordinator.lastFinished?.summary, "The backup folder isn't available. Is the drive or NAS share mounted?")
        var lines = sandbox.environment.activityLog.recentLines(10)
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasSuffix("Scheduled backup skipped: The backup folder isn't available. Is the drive or NAS share mounted?"))
        let state = sandbox.environment.scheduleStateStore.load()
        XCTAssertEqual(state.lastOutcome, .skipped)
        XCTAssertEqual(state.skipLoggedForSlot, night)

        coordinator.start(.scheduled(slot: night.addingTimeInterval(86_400)))
        await coordinator.waitUntilFinished()
        lines = sandbox.environment.activityLog.recentLines(10)
        XCTAssertEqual(lines.count, 2, "the next night's skip is logged again")
    }

    func testScheduledBackupsNeverUseTheInteractiveKeychain() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        // The password is only in the store that may show dialogs.
        sandbox.environment.unattendedCredentials = InMemoryCredentialStore()
        let coordinator = BackupCoordinator(environment: sandbox.environment)

        coordinator.start(.scheduled(slot: Date(timeIntervalSince1970: 1_800_000_000)))
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.summary, "0 new messages; demo@yahoo.com: No app password saved for demo@yahoo.com.")
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(1).first?.contains("Scheduled backup finished: 0 new messages; demo@yahoo.com: No app password saved") ?? false)

        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.summary, "4 new messages")
    }

    func testAWrongPasswordIsReported() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        try sandbox.credentials.setPassword("zzzzzzzzzzzzzzzz", for: TestSandbox.email)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        XCTAssertTrue(coordinator.lastFinished?.summary.contains("rejected the login") ?? false)
    }

    func testMissingSetupIsExplained() async throws {
        let sandbox = TestSandbox()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .failed)
        XCTAssertEqual(coordinator.lastFinished?.summary, "Add an account in Settings.")

        var config = AppConfig()
        try config.add(AccountConfig(email: TestSandbox.email, provider: .yahoo))
        try sandbox.environment.configStore.save(config)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.summary, "Choose a backup folder in Settings.")
    }

    func testActivityLogVerbs() {
        XCTAssertEqual(BackupCoordinator.verb(.completed), "finished")
        XCTAssertEqual(BackupCoordinator.verb(.stopped), "stopped")
        XCTAssertEqual(BackupCoordinator.verb(.pausedByProvider), "paused")
        XCTAssertEqual(BackupCoordinator.verb(.failed), "failed")
        XCTAssertEqual(BackupCoordinator.verb(.skipped), "skipped")
        XCTAssertEqual(BackupCoordinator.describe(.alreadyRunning("Another backup is running.")).summary, "Another backup is running.")
    }
}
