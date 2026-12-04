// UITestSupport.swift — shared steps for the UI tests: launch the app with its demo setup (temporary
// folders, in-memory passwords, the demo mail server) and open Settings from the menu bar icon.

import XCTest

extension XCUIApplication {
    /// The app launched in UI-test mode with its Settings window open on the first tab (Accounts).
    @MainActor
    static func launchedWithSettingsOpen(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        // MailReserve has no Dock icon or windows at launch: everything starts from its menu bar icon.
        let icon = app.statusItems.firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 15), "the menu bar icon appears", file: file, line: line)
        icon.click()
        let settings = app.menuItems["Settings..."]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the menu has a Settings... item", file: file, line: line)
        settings.click()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), "Settings... opens a window", file: file, line: line)
        return app
    }

    /// A Settings tab's button in the window's toolbar.
    @MainActor
    func settingsTab(_ name: String) -> XCUIElement {
        let button = toolbars.buttons[name]
        return button.exists ? button : toolbars.radioButtons[name]
    }
}

extension XCUIElement {
    /// The text of a static text element (macOS puts it in `value`, sometimes in `label`).
    var text: String {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? label
    }
}
