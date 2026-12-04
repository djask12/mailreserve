// AppModelTests.swift — what the menu bar shows: setup hints, the last backup (including ones run
// from the CLI), problems that need attention, and the icon.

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
}
