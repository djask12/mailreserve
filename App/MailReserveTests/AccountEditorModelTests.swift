// AccountEditorModelTests.swift — the Add Account / Change Password sheet: the provider guessed from
// the address, checks before connecting, Test Connection, and saving only what was tested.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class AccountEditorModelTests: XCTestCase {
    func testProviderIsGuessedFromTheAddress() {
        XCTAssertEqual(AccountEditorModel.suggestedProvider(for: "me@gmail.com"), .gmail)
        XCTAssertEqual(AccountEditorModel.suggestedProvider(for: "me@GoogleMail.com"), .gmail)
        XCTAssertEqual(AccountEditorModel.suggestedProvider(for: "me@yahoo.com"), .yahoo)
        XCTAssertEqual(AccountEditorModel.suggestedProvider(for: "me@yahoo.co.uk"), .yahoo)
        XCTAssertEqual(AccountEditorModel.suggestedProvider(for: "me@ymail.com"), .yahoo)
        XCTAssertEqual(AccountEditorModel.suggestedProvider(for: "me@fastmail.com"), .imap)
        XCTAssertNil(AccountEditorModel.suggestedProvider(for: "me@"))
        XCTAssertNil(AccountEditorModel.suggestedProvider(for: "me"))

        let editor = AccountEditorModel(mode: .add, environment: TestSandbox().environment)
        XCTAssertEqual(editor.provider, .gmail, "Gmail until there's a domain")
        editor.email = "me@yahoo.com"
        XCTAssertEqual(editor.provider, .yahoo)
        editor.chosenProvider = .imap
        editor.email = "me@gmail.com"
        XCTAssertEqual(editor.provider, .imap, "a provider picked by hand stays picked")
    }

    func testAddsAnAccountAfterASuccessfulTest() async throws {
        let sandbox = TestSandbox()
        var changes = 0
        let accounts = AccountsModel(environment: sandbox.environment, onChange: { changes += 1 })
        let editor = accounts.makeAddEditor()
        editor.email = "demo@yahoo.com"
        editor.password = "abcd abcd abcd abcd"  // as Google and Yahoo show it
        XCTAssertFalse(editor.canSave, "not before a test")

        await editor.testConnection()
        XCTAssertEqual(editor.testState, .succeeded(folderCount: 3))
        XCTAssertEqual(editor.testResult, "Connected: 3 folders.")
        XCTAssertTrue(editor.canSave)
        XCTAssertTrue(editor.save())
        accounts.didSave(editor)

        XCTAssertEqual(accounts.accounts.map(\.email), ["demo@yahoo.com"])
        XCTAssertEqual(accounts.accounts.first?.provider, .yahoo)
        XCTAssertEqual(accounts.accounts.first?.endpoint.host, "export.imap.mail.yahoo.com")
        XCTAssertEqual(try sandbox.credentials.password(for: "demo@yahoo.com"), DemoMailServer.password)
        XCTAssertEqual(changes, 1)
    }

    func testAWrongPasswordIsReportedAndNothingIsSaved() async throws {
        let sandbox = TestSandbox()
        let editor = AccountEditorModel(mode: .add, environment: sandbox.environment)
        editor.email = "demo@yahoo.com"

        editor.password = "my-normal-password"
        await editor.testConnection()
        XCTAssertEqual(editor.testResult, AccountSetupError.notAnAppPassword(provider: .yahoo, length: 18).description,
                       "the shape is checked before connecting")

        editor.password = "zzzzzzzzzzzzzzzz"
        await editor.testConnection()
        XCTAssertTrue(editor.testResult?.hasPrefix("The server rejected the login") ?? false, editor.testResult ?? "")
        XCTAssertFalse(editor.canSave)
        XCTAssertFalse(editor.save())
        XCTAssertEqual(editor.saveError, "Test the connection first.")
        XCTAssertTrue(try sandbox.environment.configStore.load().accounts.isEmpty)
        XCTAssertNil(try sandbox.credentials.password(for: "demo@yahoo.com"))
    }

    func testChangingTheFormAfterATestMeansTestingAgain() async {
        let sandbox = TestSandbox()
        let editor = AccountEditorModel(mode: .add, environment: sandbox.environment)
        editor.email = "demo@yahoo.com"
        editor.password = DemoMailServer.password
        await editor.testConnection()
        XCTAssertTrue(editor.canSave)

        editor.email = "other@yahoo.com"
        XCTAssertFalse(editor.canSave)
        XCTAssertNil(editor.testResult)
        XCTAssertFalse(editor.save())

        editor.email = "demo@yahoo.com"
        XCTAssertTrue(editor.canSave, "back to exactly what was tested")
    }

    func testOtherIMAPNeedsAServerAndPort() async throws {
        let sandbox = TestSandbox()
        let editor = AccountEditorModel(mode: .add, environment: sandbox.environment)
        editor.email = "me@fastmail.com"
        editor.password = "any password works for the shape check"
        XCTAssertEqual(editor.provider, .imap)

        await editor.testConnection()
        XCTAssertEqual(editor.testResult, "Enter the IMAP server, for example imap.example.com.")
        editor.host = "imap.fastmail.com"
        editor.port = "nine"
        await editor.testConnection()
        XCTAssertEqual(editor.testResult, "Enter the IMAP server's port (usually 993).")

        editor.port = "993"
        editor.password = DemoMailServer.password
        await editor.testConnection()
        XCTAssertTrue(editor.save())
        let account = try XCTUnwrap(sandbox.environment.configStore.load().account("me@fastmail.com"))
        XCTAssertEqual(account.endpoint, ServerEndpoint(host: "imap.fastmail.com", port: 993))
    }

    func testAnAccountThatExistsIsRefused() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let editor = AccountEditorModel(mode: .add, environment: sandbox.environment)
        editor.email = TestSandbox.email.uppercased()
        editor.password = DemoMailServer.password
        await editor.testConnection()
        XCTAssertEqual(editor.testResult, ConfigError.duplicateAccount(TestSandbox.email.uppercased()).description)
        XCTAssertFalse(editor.canSave)
    }

    func testChangesThePasswordOfAnExistingAccount() async throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        try sandbox.credentials.setPassword("oldoldoldoldoldo", for: TestSandbox.email)
        let account = try XCTUnwrap(sandbox.environment.configStore.load().account(TestSandbox.email))
        let editor = AccountsModel(environment: sandbox.environment).makePasswordEditor(for: account)
        XCTAssertEqual(editor.email, TestSandbox.email)
        XCTAssertEqual(editor.provider, .yahoo)

        editor.password = "zzzzzzzzzzzzzzzz"
        await editor.testConnection()
        XCTAssertFalse(editor.canSave, "a password the server refuses isn't saved")

        editor.password = DemoMailServer.password
        await editor.testConnection()
        XCTAssertTrue(editor.save())
        XCTAssertEqual(try sandbox.credentials.password(for: TestSandbox.email), DemoMailServer.password)
        XCTAssertEqual(try sandbox.environment.configStore.load().accounts.count, 1)
    }
}
