// AppModelTests.swift — what the menu bar shows: setup hints, the last backup (including ones run
// from the CLI), problems that need attention, when the next backup is due, and the icon.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class AppModelTests: XCTestCase {
    func testFirstLaunchAsksForSetup() async {
        let sandbox = TestSandbox()
        let model = AppModel(environment: sandbox.environment)
        await model.refresh()
        XCTAssertEqual(model.setupHint, "Add an account in Settings to start.")
        XCTAssertEqual(model.historyNote, "No backups yet.")
        XCTAssertNil(model.lastRun)
        XCTAssertTrue(model.needsAttention)
        XCTAssertEqual(model.menuBarSymbol, "exclamationmark.triangle")
    }

    func testPicksUpSettingsMadeElsewhereAndShowsTheLastBackup() async throws {
        let sandbox = TestSandbox()
        let model = AppModel(environment: sandbox.environment)
        await model.refresh()
        // As if `mailreserve account add` and `destination set` ran while the app was open.
        try sandbox.setUpAccountAndDestination()
        await model.refresh()
        XCTAssertNil(model.setupHint)
        XCTAssertEqual(model.config.accounts.map(\.email), [TestSandbox.email])

        model.coordinator.start(.manual)
        XCTAssertEqual(model.menuBarSymbol, "arrow.triangle.2.circlepath")
        await model.coordinator.waitUntilFinished()
        await model.refresh()
        XCTAssertEqual(model.lastRun?.status, .succeeded)
        XCTAssertEqual(model.lastRun?.messagesAdded, 4)
        XCTAssertNil(model.lastProblem)
        XCTAssertFalse(model.needsAttention)
        XCTAssertEqual(model.menuBarSymbol, "archivebox")
    }

    func testASkippedBackupNeedsAttentionUntilTheNextGoodOne() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let model = AppModel(environment: sandbox.environment)
        model.coordinator.start(.manual)
        await model.coordinator.waitUntilFinished()

        let archive = sandbox.archive.path
        try sandbox.useUnmountedDestination()
        model.coordinator.start(.manual)
        await model.coordinator.waitUntilFinished()
        await model.refresh()
        XCTAssertEqual(model.lastProblem, "The backup folder isn't available. Is the drive or NAS share mounted?")
        XCTAssertEqual(model.historyNote, "The backup folder isn't available. Is the drive or NAS share mounted?")
        XCTAssertEqual(model.menuBarSymbol, "exclamationmark.triangle")

        // The share is back.
        var config = try sandbox.environment.configStore.load()
        config.setDestination(archive)
        try sandbox.environment.configStore.save(config)
        model.coordinator.start(.manual)
        await model.coordinator.waitUntilFinished()
        await model.refresh()
        XCTAssertNil(model.lastProblem)
        XCTAssertFalse(model.needsAttention)
    }

    func testAConfigFromANewerVersionIsExplained() async throws {
        let sandbox = TestSandbox()
        let url = sandbox.environment.configStore.fileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version": 99, "accounts": []}"#.utf8).write(to: url)
        let model = AppModel(environment: sandbox.environment)
        await model.refresh()
        XCTAssertEqual(model.setupHint, ConfigError.unsupportedVersion(99).description)
    }

    func testShowsWhenTheNextBackupIsDue() async throws {
        let sandbox = TestSandbox()
        let threeAM = Calendar.current.date(bySettingHour: 3, minute: 0, second: 0, of: Date())!
        sandbox.environment.now = { threeAM }
        let model = AppModel(environment: sandbox.environment)
        await model.refresh()
        XCTAssertNil(model.nextBackup, "nothing about the schedule until there is something to back up")

        try sandbox.setUpAccountAndDestination()
        await model.refresh()
        XCTAssertEqual(model.nextBackup, "Automatic backups are off.")

        var config = try sandbox.environment.configStore.load()
        config.schedule = .daily(at: 2, enabledAt: threeAM.addingTimeInterval(-86_400))
        try sandbox.environment.configStore.save(config)
        model.schedule.check()  // starts last night's backup; the check also re-reads the settings
        XCTAssertEqual(model.nextBackup, "A backup is due; it starts within 15 minutes.")
        await model.coordinator.waitUntilFinished()
        await model.refresh()
        XCTAssertTrue(model.nextBackup?.hasPrefix("Next backup: tomorrow at ") ?? false, model.nextBackup ?? "")
    }
}
