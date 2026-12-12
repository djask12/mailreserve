// ScheduleControllerTests.swift — scheduled backups: a due backup starts (once), checks happen at
// start, on every scheduler tick and after the Mac wakes, an unmounted backup folder is retried at
// every check but logged once, nothing starts before setup or during another backup, and the lines
// that describe the schedule.

import AppKit
import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class ScheduleControllerTests: XCTestCase {
    /// Today at 03:00 local time: an hour after a "daily around 02:00" slot.
    private let threeAM = Calendar.current.date(bySettingHour: 3, minute: 0, second: 0, of: Date())!

    /// A sandbox whose clock is stopped at `now`, with the account and archive set up and a daily 02:00
    /// schedule switched on a few days ago.
    private func scheduledSandbox(now: Date) throws -> TestSandbox {
        let sandbox = TestSandbox()
        sandbox.environment.now = { now }
        try sandbox.setUpAccountAndDestination()
        var config = try sandbox.environment.configStore.load()
        config.schedule = .daily(at: 2, enabledAt: now.addingTimeInterval(-3 * 86_400))
        try sandbox.environment.configStore.save(config)
        return sandbox
    }

    func testNoScheduleMeansNoBackup() throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)
        XCTAssertEqual(controller.check(), .off)
        XCTAssertFalse(coordinator.isRunning)
    }

    func testADueBackupRunsOnceThenWaitsForTomorrow() async throws {
        let sandbox = try scheduledSandbox(now: threeAM)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)
        let slot = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: threeAM)!

        XCTAssertEqual(controller.check(), .due(slot: slot))
        XCTAssertEqual(coordinator.running?.trigger, .scheduled(slot: slot))
        controller.check()  // a tick during the backup changes nothing
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed)
        XCTAssertEqual(sandbox.emlFiles().count, 4)
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(1).first?.hasSuffix("Scheduled backup finished: 4 new messages") ?? false)

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: slot)!
        XCTAssertEqual(controller.check(), .notDue(next: tomorrow))
        XCTAssertFalse(coordinator.isRunning)
    }

    func testChecksAtStartAndOnEveryTick() async throws {
        let sandbox = try scheduledSandbox(now: threeAM)
        let scheduler = try XCTUnwrap(sandbox.environment.scheduler as? ManualBackgroundScheduler)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)
        var checks = 0
        controller.onCheck = { checks += 1 }

        controller.start()
        XCTAssertTrue(scheduler.isStarted)
        XCTAssertEqual(checks, 1, "checked at launch")
        XCTAssertTrue(coordinator.isRunning, "the backup missed while the Mac was off starts at once")
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(1).first?.hasSuffix("MailReserve started; automatic backups: Daily around 02:00") ?? false)
        await coordinator.waitUntilFinished()

        scheduler.fire()
        for _ in 0..<500 where checks < 2 { await Task.yield() }
        XCTAssertEqual(checks, 2, "a tick (15 minutes, or a wake) checks again")
        XCTAssertFalse(coordinator.isRunning, "nothing more is due today")

        controller.stop()
        XCTAssertFalse(scheduler.isStarted)
    }

    func testLaunchAsksToNotifyOnlyWhenAutomaticBackupsAreOn() async throws {
        let off = TestSandbox()
        let offController = ScheduleController(environment: off.environment, coordinator: BackupCoordinator(environment: off.environment))
        offController.start()
        XCTAssertNil(offController.permissionRequest)
        XCTAssertEqual(off.notifier.requests, 0)

        let sandbox = try scheduledSandbox(now: threeAM)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)
        controller.start()
        await controller.permissionRequest?.value
        XCTAssertEqual(sandbox.notifier.requests, 1)
        await coordinator.waitUntilFinished()
    }

    func testAnUnavailableFolderIsRetriedAtEveryCheckAndLoggedOnce() async throws {
        let sandbox = try scheduledSandbox(now: threeAM)
        let archive = sandbox.archive.path
        try sandbox.useUnmountedDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)

        for _ in 1...3 {
            guard case .due = controller.check() else { return XCTFail("still due after a skip") }
            await coordinator.waitUntilFinished()
            XCTAssertEqual(coordinator.lastFinished?.outcome, .skipped)
        }
        let skips = sandbox.environment.activityLog.recentLines(10).filter { $0.contains("Scheduled backup skipped") }
        XCTAssertEqual(skips.count, 1, "logged once for the night, not every 15 minutes")

        // The share is mounted again: the next check backs up.
        var config = try sandbox.environment.configStore.load()
        config.setDestination(archive)
        try sandbox.environment.configStore.save(config)
        controller.check()
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed)
        XCTAssertEqual(sandbox.emlFiles().count, 4)
    }

    func testABackupFromTheCLIIsASkipNotAFailure() async throws {
        let sandbox = try scheduledSandbox(now: threeAM)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)
        // `mailreserve backup` holds the archive's lock.
        var lock: ArchiveLock? = try ArchiveLock.acquire(at: sandbox.archive)
        _ = lock

        controller.check()
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .skipped)
        XCTAssertTrue(coordinator.lastFinished?.summary.hasPrefix("Another backup is already running") ?? false)

        lock = nil  // the CLI finished
        guard case .due = controller.check() else { return XCTFail("tried again at the next check, not an hour later") }
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed)
    }

    func testNothingStartsBeforeSetupOrDuringAnotherBackup() async throws {
        let sandbox = TestSandbox()
        let threeAM = self.threeAM
        sandbox.environment.now = { threeAM }
        var config = AppConfig()
        config.schedule = .daily(at: 2, enabledAt: threeAM.addingTimeInterval(-3 * 86_400))
        try sandbox.environment.configStore.save(config)
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = ScheduleController(environment: sandbox.environment, coordinator: coordinator)

        guard case .due = controller.check() else { return XCTFail("due") }
        XCTAssertFalse(coordinator.isRunning, "no accounts or backup folder yet")

        try sandbox.setUpAccountAndDestination()
        config = try sandbox.environment.configStore.load()
        config.schedule = .daily(at: 2, enabledAt: threeAM.addingTimeInterval(-3 * 86_400))
        try sandbox.environment.configStore.save(config)
        coordinator.start(.manual)
        controller.check()
        XCTAssertEqual(coordinator.running?.trigger, .manual, "Back Up Now is already doing the job")
        await coordinator.waitUntilFinished()
        guard case .notDue = controller.check() else { return XCTFail("the manual backup counts for tonight") }
    }

    func testDescribesTheSchedule() {
        let now = threeAM
        var state = ScheduleState()
        XCTAssertEqual(ScheduleController.describe(.off, state: state, now: now), "Automatic backups are off.")
        XCTAssertTrue(ScheduleController.describe(.notDue(next: now.addingTimeInterval(3600)), state: state, now: now).hasPrefix("Next backup: today at "))
        XCTAssertTrue(ScheduleController.describe(.notDue(next: now.addingTimeInterval(86_400)), state: state, now: now).hasPrefix("Next backup: tomorrow at "))
        XCTAssertEqual(ScheduleController.describe(.due(slot: now), state: state, now: now), "A backup is due; it starts within 15 minutes.")
        state.record(.skipped, at: now, message: "The backup folder isn't available.")
        XCTAssertEqual(ScheduleController.describe(.due(slot: now), state: state, now: now), "A backup is due but couldn't start; trying again every 15 minutes.")
        XCTAssertTrue(ScheduleController.describe(.waitingAfterFailure(until: now.addingTimeInterval(3600)), state: state, now: now).hasPrefix("The last backup failed; trying again today at "))
    }

    func testWakingTheMacTriggersACheck() async {
        let center = NotificationCenter()
        let scheduler = SystemBackgroundScheduler(identifier: "com.mailreserve.tests.\(UUID().uuidString)", wakeCenter: center, wakeDelay: .zero)
        let checks = Counter()
        let woke = expectation(description: "a check after waking")
        woke.assertForOverFulfill = false
        scheduler.start {
            checks.increment()
            woke.fulfill()
        }
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await fulfillment(of: [woke], timeout: 5)
        XCTAssertGreaterThanOrEqual(checks.value, 1)

        scheduler.stop()
        let before = checks.value
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(checks.value, before, "no checks after stop")
    }
}

/// A thread-safe count, for callbacks that arrive on other threads.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
