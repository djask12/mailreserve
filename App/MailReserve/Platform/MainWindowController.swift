// MainWindowController.swift — the main window, and the Dock icon that's there only while it's open.
//
// An AppKit window with SwiftUI inside. A SwiftUI `Window` could open by itself when the app starts
// (macOS 14 can't be told not to), and MailReserve must start quietly in the menu bar.

import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private(set) var window: NSWindow?

    init(model: AppModel) {
        self.model = model
    }

    /// Opens the window, or brings it to the front.
    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeWindow() -> NSWindow {
        let content = NSHostingController(rootView: BrowserView(environment: model.environment, coordinator: model.coordinator, searchIndex: model.searchIndex))
        content.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: content)
        window.title = "MailReserve"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.contentMinSize = NSSize(width: 800, height: 400)
        window.isReleasedWhenClosed = false  // ARC frees it
        window.center()
        window.setFrameAutosaveName("main")  // remembers size and place
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window = nil  // also frees the lists and the open email
        NSApp.setActivationPolicy(.accessory)
    }
}
