// AddAccountUITests.swift — adding a Yahoo account in Settings, against the demo mail server: fill in
// the form, Test Connection succeeds, Add, and the account is listed.

import XCTest

final class AddAccountUITests: XCTestCase {
    /// The demo server's only accepted password (DemoMailServer.password in the app).
    private let demoPassword = "abcdabcdabcdabcd"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAddAYahooAccount() {
        let app = XCUIApplication.launchedWithSettingsOpen()
        defer { app.terminate() }

        let add = app.buttons["accounts.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.click()

        let email = app.textFields["account.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 5), "the Add Account sheet opens")
        email.click()
        email.typeText("demo@yahoo.com")
        let password = app.secureTextFields["account.password"]
        password.click()
        password.typeText(demoPassword)

        let save = app.buttons["account.save"]
        XCTAssertFalse(save.isEnabled, "Add waits for a successful connection test")
        app.buttons["account.test"].click()
        let result = app.staticTexts["account.testResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertEqual(result.text, "Connected: 3 folders.")

        XCTAssertTrue(save.isEnabled)
        save.click()
        XCTAssertTrue(app.staticTexts["demo@yahoo.com"].waitForExistence(timeout: 5), "the new account is listed")
        XCTAssertTrue(app.staticTexts["Yahoo"].exists, "as a Yahoo account (guessed from the address)")
        XCTAssertFalse(app.staticTexts["accounts.empty"].exists)
    }
}
