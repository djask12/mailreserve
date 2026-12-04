// UITestSupport.swift — shared steps for the UI tests: launch the app with its demo setup (temporary
// folders, in-memory passwords, the demo mail server), clear system dialogs out of the way, and open
// Settings from the menu bar icon.

import XCTest

extension XCUIApplication {
    /// The app launched in UI-test mode with its Settings window open on the first tab (Accounts).
    @MainActor
    static func launchedWithSettingsOpen(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        dismissSystemDialogs()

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

    /// GitHub's macOS runners can show a system dialog (from UserNotificationCenter) in the middle of
    /// the screen, on top of the Settings window: a click meant for a tab lands on the dialog instead
    /// (CI run 47244924982). Close any such dialog, logging what it said.
    @MainActor
    static func dismissSystemDialogs() {
        let center = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
        for _ in 0..<5 {
            let dialog = center.dialogs.firstMatch
            guard dialog.exists else { return }
            let texts = dialog.staticTexts.allElementsBoundByIndex.map(\.text)
            let buttons = dialog.buttons.allElementsBoundByIndex
            print("UI tests: closing a system dialog: \(texts) buttons: \(buttons.map(\.title))")
            let preferred = ["Close", "OK", "Cancel", "Don't Allow", "Not Now", "Later"]
            let button = preferred.lazy.compactMap { title in buttons.first { $0.title == title || $0.label == title } }.first
                ?? buttons.first
            guard let button else { return }
            button.click()
            _ = dialog.waitForNonExistence(timeout: 2)
        }
    }

    /// A Settings tab's button in the window's toolbar.
    @MainActor
    func settingsTab(_ name: String) -> XCUIElement {
        Self.dismissSystemDialogs()  // in case one appeared since launch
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
