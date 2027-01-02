// MailReserveApp.swift — the app's entry point: an icon in the menu bar with its menu, and a Settings
// window. MailReserve runs quietly in the background and backs up on its schedule. There is a Dock icon
// only while the main window is open (see MainWindowController; LSUIElement in the target settings).

import MailReserveKit
import SwiftUI

@main
struct MailReserveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: appDelegate.model, openMainWindow: { appDelegate.mainWindow.show() })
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
