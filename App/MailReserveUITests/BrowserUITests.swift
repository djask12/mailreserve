// BrowserUITests.swift — from the menu to reading an email in the main window, and searching.

import XCTest

final class BrowserUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Starts the app and opens the main window.
    @MainActor
    private func openWindow() -> XCUIApplication {
        let app = XCUIApplication()
        // Starts with the demo account already set up and backed up.
        app.launchArguments = ["-uiTesting", "-uiTestingBackedUp"]
        app.launch()
        XCUIApplication.dismissSystemDialogs()

        let icon = app.statusItems.firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 15), "the menu bar icon appears")
        XCTAssertEqual(app.windows.count, 0, "no window opens by itself")
        icon.click()
        let open = app.menuItems["Open MailReserve"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        return app
    }

    @MainActor
    func testReadAnEmail() {
        let app = openWindow()
        defer { app.terminate() }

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
    @MainActor
    func testSearch() {
        let app = openWindow()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let total = app.staticTexts["browser.total"]
        func expectTotal(_ text: String, _ message: String) {
            let found = XCTWaiter().wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@ OR label == %@", text, text), object: total
            )], timeout: 15)
            XCTAssertEqual(found, .completed, "\(message). The window has: \(window.debugDescription)")
        }

        let box = window.textFields["search.text"]
        XCTAssertTrue(box.waitForExistence(timeout: 15), "there's a search box")
        box.click()
        box.typeText("demo mess")
        expectTotal("4 emails", "found as soon as the mail is indexed, without finishing the word")

        // A filter, and its chip to remove it.
        window.buttons["search.filters"].click()
        let attachment = app.checkBoxes["filter.attachment"]
        XCTAssertTrue(attachment.waitForExistence(timeout: 5))
        attachment.click()
        expectTotal("0 emails", "no demo email has an attachment")
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["search.chip.attachment"].click()
        expectTotal("4 emails", "the filter is gone")

        // The sidebar narrows the search down.
        app.staticTexts["Sent"].click()
        expectTotal("1 email", "only the match in Sent")
        XCTAssertTrue(window.buttons["search.chip.mailbox"].exists)
        window.staticTexts["Demo message 1000"].firstMatch.click()
        let subject = app.staticTexts["preview.subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 10), "the result opens")
        XCTAssertEqual(subject.text, "Demo message 1000")
    }

    @MainActor
    func testAttachments() {
        let app = openWindow()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.staticTexts["Your invoice"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.click()
        let names = window.staticTexts.matching(identifier: "attachment.name")
        XCTAssertTrue(names.firstMatch.waitForExistence(timeout: 10), "the attachments are listed. The window has: \(window.debugDescription)")
        XCTAssertEqual(names.count, 2)
        XCTAssertEqual(names.element(boundBy: 0).text, "_invoice.txt")
        let open = window.buttons.matching(identifier: "attachment.open")
        XCTAssertTrue(open.element(boundBy: 0).isEnabled, "a document can be opened")
        XCTAssertFalse(open.element(boundBy: 1).isEnabled, "a script can't")
        XCTAssertTrue(window.buttons.matching(identifier: "attachment.save").element(boundBy: 1).isEnabled, "but it can be saved")

        window.staticTexts["Demo message 1"].firstMatch.click()
        XCTAssertTrue(names.firstMatch.waitForNonExistence(timeout: 10), "no attachments here")
    }

    @MainActor
    func testLoadImages() {
        let app = openWindow()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = window.staticTexts["Spring news"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.click()
        let load = window.buttons["preview.loadImages"]
        XCTAssertTrue(load.waitForExistence(timeout: 10), "offers to load the picture")
        load.click()
        XCTAssertTrue(load.waitForNonExistence(timeout: 10), "done for this email")

        window.staticTexts["Demo message 1"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["preview.subject"].waitForExistence(timeout: 10))
        XCTAssertFalse(load.exists, "no remote images here")
        row.click()
        XCTAssertTrue(load.waitForExistence(timeout: 10), "blocked again")
    }
}
