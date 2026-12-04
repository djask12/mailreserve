// AccountsModelTests.swift — the Accounts tab's list (accounts added with the CLI show up) and Remove.

import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class AccountsModelTests: XCTestCase {
    func testListsAccountsAndRemovesOne() throws {
        let sandbox = TestSandbox()
        var changes = 0
        let model = AccountsModel(environment: sandbox.environment, onChange: { changes += 1 })
        model.load()
        XCTAssertTrue(model.accounts.isEmpty)

        // As if `mailreserve account add` ran while Settings was open.
        try sandbox.setUpAccountAndDestination()
        model.load()
        XCTAssertEqual(model.accounts.map(\.email), [TestSandbox.email])
        XCTAssertEqual(AccountsModel.serverDescription(model.accounts[0]), "Yahoo")

        model.remove(model.accounts[0])
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertNil(try sandbox.credentials.password(for: TestSandbox.email))
        XCTAssertEqual(changes, 1)
        XCTAssertNil(model.error)
    }

    func testRemovingAnAccountThatIsAlreadyGoneIsExplained() throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let model = AccountsModel(environment: sandbox.environment)
        model.load()
        let account = model.accounts[0]
        // Removed with the CLI meanwhile.
        try sandbox.environment.accountSetup.remove(account.email)
        model.remove(account)
        XCTAssertEqual(model.error, ConfigError.unknownAccount(account.email).description)
    }

    func testOtherIMAPAccountsShowTheirServer() throws {
        let account = try AccountConfig(email: "me@fastmail.com", provider: .imap, endpoint: ServerEndpoint(host: "imap.fastmail.com", port: 993))
        XCTAssertEqual(AccountsModel.serverDescription(account), "imap.fastmail.com:993")
    }
}
