// LaunchUITests.swift — the app starts (with the demo server and temporary folders) and its Settings
// window shows the History tab. More flows arrive with Settings in M2 PR 4.

import XCTest

final class LaunchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSettingsOpensOnHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "the Settings window opens at launch in UI tests")
        let note = app.staticTexts["history.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertEqual(note.value as? String ?? note.label, "No backup folder chosen yet.")
    }
}
