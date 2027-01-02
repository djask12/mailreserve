// SearchIndexControllerTests.swift — background search indexing in the app: after a backup, making
// way for the next one, and the line in the menu.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class SearchIndexControllerTests: XCTestCase {
    private func progress(_ sandbox: TestSandbox) throws -> SearchProgress? {
        let config = try sandbox.environment.configStore.load()
        guard case .ready(let archive) = try SearchArchive.open(config: config, supportDirectory: sandbox.environment.supportDirectory) else { return nil }
        return try archive.progress()
    }

    /// Waits for the indexing that follows a backup, which starts a moment later.
    private func waitUntilIndexed(_ count: Int, _ sandbox: TestSandbox) async throws {
        for _ in 0..<200 {
            if try progress(sandbox)?.indexed == count { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("only \(String(describing: try progress(sandbox))) indexed")
    }

    func testNewMailIsIndexedAfterABackup() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let model = AppModel(environment: sandbox.environment)
        model.coordinator.start(.manual)
        await model.coordinator.waitUntilFinished()
        try await waitUntilIndexed(4, sandbox)
        await model.searchIndex.waitUntilFinished()
        XCTAssertNil(model.searchNote, "nothing to show once it's done")
    }

    func testDoesNotStartDuringABackup() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        let controller = SearchIndexController(environment: sandbox.environment, coordinator: coordinator)
        coordinator.start(.manual)
        controller.start()
        await controller.waitUntilFinished()
        await coordinator.waitUntilFinished()
        XCTAssertEqual(try progress(sandbox)?.indexed, 0)

        controller.start()
        await controller.waitUntilFinished()
        XCTAssertEqual(try progress(sandbox)?.indexed, 4)
    }

    func testABackupStopsIndexing() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let model = AppModel(environment: sandbox.environment)
        model.searchIndex.start()
        model.coordinator.start(.manual)
        // Must end by itself rather than run alongside the backup.
        await model.searchIndex.waitUntilFinished()
        await model.coordinator.waitUntilFinished()
        try await waitUntilIndexed(4, sandbox)
    }

    func testNothingSetUpIsNotAProblem() async {
        let sandbox = TestSandbox()
        let model = AppModel(environment: sandbox.environment)
        model.searchIndex.start()
        await model.searchIndex.waitUntilFinished()
        XCTAssertNil(model.searchNote)
    }
}
