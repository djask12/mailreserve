// FoldersModelTests.swift — the Folders tab: the server's folders with what's backed up, ticking them
// on and off (saved to config.json), Gmail's note, and the explanations when there's nothing to show.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class FoldersModelTests: XCTestCase {
    func testShowsTheServersFoldersAndSavesChoices() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        var changes = 0
        let model = FoldersModel(environment: sandbox.environment, onChange: { changes += 1 })
        model.loadAccounts()
        XCTAssertEqual(model.selectedID, TestSandbox.email)
        await model.loadFolders()

        XCTAssertNil(model.message)
        XCTAssertNil(model.gmailNote)
        XCTAssertEqual(model.rows.map(\.name), ["INBOX", "Sent", "Spam"])
        XCTAssertEqual(model.rows.map(\.isBackedUp), [true, true, false])
        XCTAssertEqual(model.rows.map(\.canToggle), [true, true, false])
        XCTAssertEqual(FoldersModel.detail(for: model.rows[2]), "spam, skipped")

        model.setBackedUp("Sent", false)
        XCTAssertEqual(model.rows.map(\.isBackedUp), [true, false, false])
        XCTAssertEqual(try sandbox.environment.configStore.load().account(TestSandbox.email)?.excludedFolders, ["Sent"])
        XCTAssertEqual(changes, 1)

        model.setBackedUp("Sent", true)
        XCTAssertEqual(model.rows.map(\.isBackedUp), [true, true, false])
        XCTAssertEqual(try sandbox.environment.configStore.load().account(TestSandbox.email)?.excludedFolders, [])
    }

    func testAFolderChoiceKeepsOtherSettingsMadeWithTheCLI() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let model = FoldersModel(environment: sandbox.environment)
        model.loadAccounts()
        await model.loadFolders()

        // `mailreserve destination set` while the tab is open.
        var config = try sandbox.environment.configStore.load()
        config.setDestination("/elsewhere")
        try sandbox.environment.configStore.save(config)

        model.setBackedUp("INBOX", false)
        let saved = try sandbox.environment.configStore.load()
        XCTAssertEqual(saved.destination, "/elsewhere")
        XCTAssertEqual(saved.account(TestSandbox.email)?.excludedFolders, ["INBOX"])
    }

    func testGmailHasNothingToTick() async throws {
        let sandbox = TestSandbox()
        var config = try sandbox.environment.configStore.load()
        try config.add(AccountConfig(email: "demo@gmail.com", provider: .gmail))
        try sandbox.environment.configStore.save(config)
        try sandbox.credentials.setPassword(DemoMailServer.password, for: "demo@gmail.com")

        let model = FoldersModel(environment: sandbox.environment)
        model.loadAccounts()
        await model.loadFolders()
        XCTAssertNotNil(model.gmailNote)
        XCTAssertFalse(model.rows.isEmpty)
        XCTAssertTrue(model.rows.allSatisfy { !$0.canToggle })
    }

    func testExplainsWhyThereAreNoFolders() async throws {
        let sandbox = TestSandbox()
        let model = FoldersModel(environment: sandbox.environment)
        model.loadAccounts()
        XCTAssertEqual(model.message, "Add an account first.")

        try sandbox.setUpAccountAndDestination()
        try sandbox.credentials.removePassword(for: TestSandbox.email)
        model.loadAccounts()
        await model.loadFolders()
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertEqual(model.message, "Couldn't list the folders: No app password is saved for \(TestSandbox.email). Use Change Password in Accounts.")

        try sandbox.credentials.setPassword("zzzzzzzzzzzzzzzz", for: TestSandbox.email)
        await model.loadFolders()
        XCTAssertTrue(model.message?.hasPrefix("Couldn't list the folders: The server rejected the login") ?? false, model.message ?? "")
    }
}
