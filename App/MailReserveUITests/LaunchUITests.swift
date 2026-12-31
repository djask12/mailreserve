// LaunchUITests.swift — the app starts (with the demo server and temporary folders), its menu bar icon
// opens Settings on the Accounts tab, and the Summary and History tabs explain that nothing has been
// set up yet.

import XCTest

final class LaunchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testMenuOpensSettings() {
        let app = XCUIApplication.launchedWithSettingsOpen()
        defer { app.terminate() }

        XCTAssertTrue(app.staticTexts["accounts.empty"].waitForExistence(timeout: 10), "Settings opens on Accounts")

        let summary = app.settingsTab("Summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 5), "a Summary tab")
        summary.click()
        let summaryNote = app.staticTexts["summary.note"]
        XCTAssertTrue(summaryNote.waitForExistence(timeout: 10))
        XCTAssertEqual(summaryNote.text, "No backup folder chosen yet.")

        let history = app.settingsTab("History")
        XCTAssertTrue(history.waitForExistence(timeout: 5), "a History tab")
        history.click()
        let note = app.staticTexts["history.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertEqual(note.text, "No backup folder chosen yet.")
    }
}
