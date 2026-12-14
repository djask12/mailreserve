// FoldersModelTests.swift — the Folders tab: the server's folders with what's backed up, ticking them
// on and off (saved to config.json), Gmail's note, the explanations when there's nothing to show, and
// logging in only once per account (FolderListCache) until Reload, a password change or a removal.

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

    // MARK: Saved folder lists

    /// Counts logins to the demo server.
    private func countLogins(_ sandbox: TestSandbox) -> LoginCounter {
        let counter = LoginCounter()
        let server = sandbox.server
        sandbox.environment.makeService = { _, password in
            counter.add()
            return server.service(password: password)
        }
        return counter
    }

    func testOpeningTheTabAgainUsesTheSavedListAndReloadAsksTheServer() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let logins = countLogins(sandbox)
        let cache = FolderListCache()

        let first = FoldersModel(environment: sandbox.environment, cache: cache)
        first.loadAccounts()
        await first.loadFolders()
        XCTAssertEqual(logins.count, 1)
        first.setBackedUp("Sent", false)

        // The Settings window was closed and opened again: a new model, the same cache.
        let second = FoldersModel(environment: sandbox.environment, cache: cache)
        second.loadAccounts()
        await second.loadFolders()
        XCTAssertEqual(logins.count, 1, "no login for a list already fetched")
        XCTAssertEqual(second.rows.map(\.name), ["INBOX", "Sent", "Spam"])
        XCTAssertEqual(second.rows.map(\.isBackedUp), [true, false, false], "choices come from config.json, not the cache")

        await second.loadFolders(reload: true)
        XCTAssertEqual(logins.count, 2, "Reload asks the server")
        XCTAssertEqual(second.rows.map(\.name), ["INBOX", "Sent", "Spam"])
    }

    func testAPasswordChangeOrRemovalDropsTheSavedList() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let logins = countLogins(sandbox)
        let cache = FolderListCache()
        let folders = FoldersModel(environment: sandbox.environment, cache: cache)
        let accounts = AccountsModel(environment: sandbox.environment, folderLists: cache)
        accounts.load()
        folders.loadAccounts()
        await folders.loadFolders()
        XCTAssertEqual(logins.count, 1)

        accounts.didSave(accounts.makeAddEditor())
        await folders.loadFolders()
        XCTAssertEqual(logins.count, 1, "adding another account keeps this one's list")

        accounts.didSave(accounts.makePasswordEditor(for: accounts.accounts[0]))
        await folders.loadFolders()
        XCTAssertEqual(logins.count, 2, "a new password logs in again")

        accounts.remove(accounts.accounts[0])
        XCTAssertNil(cache.folders(for: try AccountConfig(email: TestSandbox.email, provider: .yahoo)))
    }

    func testAListFromAnotherServerIsNotUsed() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let logins = countLogins(sandbox)
        let cache = FolderListCache()
        let model = FoldersModel(environment: sandbox.environment, cache: cache)
        model.loadAccounts()
        await model.loadFolders()

        // `mailreserve account add` again with another server, while the app runs.
        var config = try sandbox.environment.configStore.load()
        var account = try XCTUnwrap(config.account(TestSandbox.email))
        account.endpoint = ServerEndpoint(host: "imap.example.net", port: 993)
        try config.update(account)
        try sandbox.environment.configStore.save(config)

        model.loadAccounts()
        await model.loadFolders()
        XCTAssertEqual(logins.count, 2)
    }

    func testAccountsRemovedWithTheCLIAreForgotten() throws {
        let cache = FolderListCache()
        let kept = try AccountConfig(email: "a@yahoo.com", provider: .yahoo)
        let gone = try AccountConfig(email: "b@yahoo.com", provider: .yahoo)
        let list = [IMAPFolder(name: "INBOX")]
        cache.store(list, for: kept)
        cache.store(list, for: gone)
        cache.keepOnly([kept])
        XCTAssertEqual(cache.folders(for: kept), list)
        XCTAssertNil(cache.folders(for: gone))
    }
}

/// Counts how often the tests' mail server is connected to.
private final class LoginCounter: @unchecked Sendable {
    // @unchecked: `value` is only touched while holding `lock`.
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func add() {
        lock.withLock { value += 1 }
    }
}
