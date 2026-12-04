// MailReserveApp.swift — the app's entry point: an icon in the menu bar with its menu, and a Settings
// window. There is no Dock icon (LSUIElement in Config/Base.xcconfig's target settings): MailReserve
// runs quietly in the background and backs up on its schedule.

import MailReserveKit
import SwiftUI

@main
struct MailReserveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: appDelegate.model)
        } label: {
            Image(systemName: appDelegate.model.menuBarSymbol)
                .accessibilityLabel("MailReserve")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(model: appDelegate.model)
        }
    }
}
