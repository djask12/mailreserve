// BackupCoordinatorTests.swift — running backups from the app: one at a time, Stop, how each result
// is summarised, what is recorded for the schedule (schedule-state.json and activity.log), and when a
// scheduled backup that keeps not happening sends a notification.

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
        let lines = sandbox.environment.activityLog.recentLines(2)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.first?.contains("Scheduled backup finished: 0 new messages; demo@yahoo.com: No app password saved") ?? false)
        XCTAssertTrue(lines.last?.hasSuffix("Sent a notification: A scheduled backup failed") ?? false, "the refusal is reported")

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

    // MARK: Missed-backup notifications

    func testASkipNotifiesOnceWhenItLastsAnHour() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        try sandbox.useUnmountedDestination()
        let night = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TestClock(night.addingTimeInterval(14 * 60))
        sandbox.use(clock)
        let coordinator = BackupCoordinator(environment: sandbox.environment)

        // A check every 15 minutes, as the schedule does: 02:14, 02:29, ... 03:14.
        for _ in 0..<4 {
            coordinator.start(.scheduled(slot: night))
            await coordinator.waitUntilFinished()
            clock.advance(minutes: 15)
        }
        XCTAssertTrue(sandbox.notifier.posted.isEmpty, "less than an hour since the first skip")

        coordinator.start(.scheduled(slot: night))  // an hour after the first skip
        await coordinator.waitUntilFinished()
        XCTAssertEqual(sandbox.notifier.posted, [RecordingNotifier.Posted(
            title: "A scheduled backup hasn't run",
            body: "The backup folder isn't available. Is the drive or NAS share mounted? MailReserve keeps trying and backs up as soon as it can."
        )])
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(1).first?.hasSuffix("Sent a notification: A scheduled backup hasn't run") ?? false)
        XCTAssertEqual(sandbox.environment.scheduleStateStore.load().missed?.notified, true)

        clock.advance(minutes: 15)
        coordinator.start(.scheduled(slot: night))
        await coordinator.waitUntilFinished()
        XCTAssertEqual(sandbox.notifier.posted.count, 1, "one notification per night")

        // The next night, still not mounted: one more.
        let nextNight = night.addingTimeInterval(86_400)
        clock.advance(minutes: 24 * 60)
        coordinator.start(.scheduled(slot: nextNight))
        await coordinator.waitUntilFinished()
        clock.advance(minutes: 60)
        coordinator.start(.scheduled(slot: nextNight))
        await coordinator.waitUntilFinished()
        XCTAssertEqual(sandbox.notifier.posted.count, 2)
    }

    func testABackupThatWorksAgainRemovesTheNotification() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let archive = try sandbox.environment.configStore.load()
        try sandbox.useUnmountedDestination()
        let night = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TestClock(night)
        sandbox.use(clock)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.scheduled(slot: night))
        await coordinator.waitUntilFinished()
        clock.advance(minutes: 60)
        coordinator.start(.scheduled(slot: night))
        await coordinator.waitUntilFinished()
        XCTAssertEqual(sandbox.notifier.posted.count, 1)
        XCTAssertEqual(sandbox.notifier.removals, 0)

        // The NAS is back; the user runs a backup by hand.
        try sandbox.environment.configStore.save(archive)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed)
        XCTAssertEqual(sandbox.notifier.removals, 1)
        XCTAssertNil(sandbox.environment.scheduleStateStore.load().missed)
    }

    func testAFailureThatNeedsTheUserNotifiesAtOnce() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        // The Keychain refuses scheduled backups (the 2 a.m. problem from the M2 test week).
        sandbox.environment.unattendedCredentials = InMemoryCredentialStore()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let night = Date(timeIntervalSince1970: 1_800_000_000)

        coordinator.start(.scheduled(slot: night))
        await coordinator.waitUntilFinished()
        XCTAssertEqual(sandbox.notifier.posted, [RecordingNotifier.Posted(
            title: "A scheduled backup failed",
            body: "0 new messages; demo@yahoo.com: No app password saved for demo@yahoo.com. Open MailReserve from the menu bar for details."
        )])
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed, "completed with errors, as far as the schedule goes")
        XCTAssertEqual(sandbox.notifier.removals, 0, "the alert just posted stays")
    }

    func testBackupsStartedByHandNeverNotify() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        try sandbox.useUnmountedDestination()
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        sandbox.use(clock)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        for _ in 0..<3 {
            coordinator.start(.manual)
            await coordinator.waitUntilFinished()
            clock.advance(minutes: 60)
        }
        XCTAssertEqual(coordinator.lastFinished?.outcome, .skipped)
        XCTAssertTrue(sandbox.notifier.posted.isEmpty)
        XCTAssertNil(sandbox.environment.scheduleStateStore.load().missed)
    }

    func testWhichProblemsNotify() {
        XCTAssertNil(BackupCoordinator.describe(.alreadyRunning("Another backup is running.")).problem,
                     "the CLI is backing up: nothing is missed")
        XCTAssertEqual(BackupCoordinator.describe(.destinationUnavailable(.missing(volumeLikelyUnmounted: true))).problem, .notRunYet)
        XCTAssertEqual(BackupCoordinator.describe(.noAccounts).problem, .failed)
        XCTAssertEqual(BackupCoordinator.describe(.noDestination).problem, .failed)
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
