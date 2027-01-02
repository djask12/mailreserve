// BrowserUITests.swift — from the menu to reading an email in the main window.

import XCTest

final class BrowserUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testReadAnEmail() {
        let app = XCUIApplication()
        // Starts with the demo account already set up and backed up.
        app.launchArguments = ["-uiTesting", "-uiTestingBackedUp"]
        app.launch()
        defer { app.terminate() }
        XCUIApplication.dismissSystemDialogs()

        let icon = app.statusItems.firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 15), "the menu bar icon appears")
        XCTAssertEqual(app.windows.count, 0, "no window opens by itself")
        icon.click()
        let open = app.menuItems["Open MailReserve"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()

        let sent = app.staticTexts["Sent"]
        XCTAssertTrue(sent.waitForExistence(timeout: 15), "the sidebar lists the folders")
        sent.click()
        // Only among the window's texts: searching all elements, menus included, takes minutes.
        let row = app.windows.firstMatch.staticTexts["Demo message 1000"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the folder's email is listed")
        row.click()

        let subject = app.staticTexts["preview.subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 10), "the email opens beside the list")
        XCTAssertEqual(subject.text, "Demo message 1000")
        // Text in a web page is the element's value, and includes the line break at its end.
        let text = app.windows.firstMatch.staticTexts
            .matching(NSPredicate(format: "value CONTAINS 'This is demo message 1000.' OR label CONTAINS 'This is demo message 1000.'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), "its text is shown. The window has: \(app.windows.firstMatch.debugDescription)")
    }
}
