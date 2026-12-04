// ScheduleUITests.swift — switching on automatic backups in the Schedule tab shows when the next one
// runs, and asks to open MailReserve at login.

import XCTest

final class ScheduleUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSwitchOnDailyBackups() {
        let app = XCUIApplication.launchedWithSettingsOpen()
        defer { app.terminate() }

        let tab = app.settingsTab("Schedule")
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "a Schedule tab")
        tab.click()

        let next = app.staticTexts["schedule.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertEqual(next.text, "Automatic backups are off.")

        let enabled = app.checkBoxes["schedule.enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        enabled.click()

        // The line updates once the choice is saved.
        let deadline = Date().addingTimeInterval(10)
        while !next.text.hasPrefix("Next backup: "), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(next.text.hasPrefix("Next backup: "), next.text)
        XCTAssertTrue(app.staticTexts["schedule.loginItemNote"].exists, "suggests Open at Login")
    }
}
