// DestinationModelTests.swift — the Backup Folder tab and its bookmark: choosing a folder (created and
// marked as an archive), refusing a mistyped one, following a folder that moved, and backups doing the
// same.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class DestinationModelTests: XCTestCase {
    func testChoosesAFolderAndSavesItWithABookmark() async throws {
        let sandbox = TestSandbox()
        var changes = 0
        let model = DestinationModel(environment: sandbox.environment, onChange: { changes += 1 })
        await model.load()
        XCTAssertNil(model.path)
        XCTAssertEqual(model.statusText, "No backup folder chosen yet.")

        let folder = sandbox.directory.appendingPathComponent("Chosen", isDirectory: true)
        await model.choose(folder)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.path, folder.path)
        XCTAssertEqual(model.statusText, "Ready.")
        XCTAssertNotNil(try ArchiveMarker.open(at: folder), "the folder is created and marked as an archive")
        let config = try sandbox.environment.configStore.load()
        XCTAssertEqual(config.destination, folder.path)
        XCTAssertNotNil(config.destinationBookmark)
        XCTAssertEqual(changes, 1)
    }

    func testAFolderWhoseParentIsMissingIsRefused() async throws {
        let sandbox = TestSandbox()
        let model = DestinationModel(environment: sandbox.environment)
        let missingParent = sandbox.directory.appendingPathComponent("Typo", isDirectory: true)
        await model.choose(missingParent.appendingPathComponent("Mail", isDirectory: true))
        XCTAssertEqual(model.error, DestinationSetupError.parentMissing(missingParent.path).description)
        XCTAssertNil(model.path)
        XCTAssertNil(try sandbox.environment.configStore.load().destination)
    }

    func testFollowsAFolderThatMoved() async throws {
        let sandbox = TestSandbox()
        let model = DestinationModel(environment: sandbox.environment)
        let before = sandbox.directory.appendingPathComponent("Before", isDirectory: true)
        let after = sandbox.directory.appendingPathComponent("After", isDirectory: true)
        await model.choose(before)
        try FileManager.default.moveItem(at: before, to: after)

        await model.load()
        XCTAssertEqual(model.path.map(Self.realPath), Self.realPath(after.path))
        XCTAssertEqual(model.statusText, "Ready.")
        let config = try sandbox.environment.configStore.load()
        XCTAssertEqual(config.destination.map(Self.realPath), Self.realPath(after.path), "saved, so the CLI follows too")
        XCTAssertNil(DestinationBookmark.followed(config), "nothing left to follow")
    }

    func testABookmarkThatCantBeResolvedLeavesThePathAlone() async throws {
        let sandbox = TestSandbox()
        let model = DestinationModel(environment: sandbox.environment)
        let folder = sandbox.directory.appendingPathComponent("Share", isDirectory: true)
        await model.choose(folder)
        // Like a NAS share that isn't mounted: the folder is gone.
        try FileManager.default.removeItem(at: folder)

        await model.load()
        XCTAssertEqual(model.path, folder.path)
        XCTAssertEqual(model.statusText, "The backup folder doesn't exist.")
        XCTAssertEqual(try sandbox.environment.configStore.load().destination, folder.path)
    }

    func testABackupFollowsAFolderThatMoved() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        var config = try sandbox.environment.configStore.load()
        config.setDestination(sandbox.archive.path, bookmark: DestinationBookmark.make(for: sandbox.archive))
        try sandbox.environment.configStore.save(config)
        let moved = sandbox.directory.appendingPathComponent("Renamed", isDirectory: true)
        try FileManager.default.moveItem(at: sandbox.archive, to: moved)

        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        XCTAssertEqual(coordinator.lastFinished?.outcome, .completed, coordinator.lastFinished?.summary ?? "")
        let emls = FileManager.default.enumerator(at: moved, includingPropertiesForKeys: nil)?
            .compactMap { ($0 as? URL)?.pathExtension == "eml" ? $0 : nil } ?? []
        XCTAssertEqual(emls.count, 4)
        XCTAssertEqual(try sandbox.environment.configStore.load().destination.map(Self.realPath), Self.realPath(moved.path))
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(5).contains { $0.contains("The backup folder moved; now using") })
    }

    /// The temporary folder is reached through a symlink (/var -> /private/var); compare real paths.
    private static func realPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
