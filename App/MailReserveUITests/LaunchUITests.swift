// LaunchUITests.swift — the app starts (with the demo server and temporary folders), its menu bar icon
// opens the menu, and "Settings..." opens the Settings window on the History tab. More flows arrive with
// Settings in M2 PR 4.

import XCTest

final class LaunchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testMenuOpensSettingsOnHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        defer { app.terminate() }

        // MailReserve has no Dock icon or windows at launch: everything starts from its menu bar icon.
        let icon = app.statusItems.firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 15), "the menu bar icon appears")
        icon.click()
        let settings = app.menuItems["Settings..."]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the menu has a Settings... item")
        settings.click()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), "Settings... opens a window")
        let note = app.staticTexts["history.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertEqual(note.value as? String ?? note.label, "No backup folder chosen yet.")
    }
}
