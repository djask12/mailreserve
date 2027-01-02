// AppDelegate.swift — app lifecycle: picks the environment (real, UI test or unit test), refreshes
// the menu and starts the schedule at launch, opens the main window when asked, and makes quitting during a backup stop it cleanly first.

import AppKit
import MailReserveKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Created on first use (on the main actor): NSObject's own init can't build main-actor state.
    private(set) lazy var model = AppModel(environment: LaunchMode.current.makeEnvironment())

    private(set) lazy var mainWindow = MainWindowController(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard LaunchMode.current != .unitTests else { return }
        removeTemporaryCopies()
        #if DEBUG
        if LaunchMode.current == .uiTests, ProcessInfo.processInfo.arguments.contains("-uiTestingBackedUp") { backUpDemoAccount() }
        #endif
        Task { await model.refresh() }
        // Check now (a backup missed while the Mac was off runs straight away), then every 15 minutes
        // and after each wake.
        model.schedule.start()
        // Settings opens only from the menu (SwiftUI's openSettings). The old
        // `showSettingsWindow:` action does nothing for a SwiftUI Settings window on macOS 14+.
    }

    /// The window is closed, not the app: backups go on.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon, or opening the app again while it's running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        mainWindow.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard LaunchMode.current != .unitTests else { return }
        removeTemporaryCopies()
    }

    private func removeTemporaryCopies() {
        try? FileManager.default.removeItem(at: model.environment.temporaryCopies)
    }

    #if DEBUG
    /// Sets up the demo account and backs it up, for UI tests that need mail to look at.
    private func backUpDemoAccount() {
        let environment = model.environment
        do {
            let archive = environment.supportDirectory.deletingLastPathComponent().appendingPathComponent("archive", isDirectory: true)
            // The sandbox's own folder isn't there until something is written to it.
            try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try DestinationSetup.prepare(archive)
            var config = AppConfig(destination: archive.path)
            try config.add(AccountConfig(email: "demo@yahoo.com", provider: .yahoo))
            try environment.configStore.save(config)
            try environment.credentials.setPassword(DemoMailServer.password, for: "demo@yahoo.com")
            model.coordinator.start(.manual)
        } catch {
            fatalError("The demo account couldn't be set up: \(error)")
        }
    }
    #endif

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.coordinator.isRunning else { return .terminateNow }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "A backup is running"
        alert.informativeText = "Stop it and quit? Everything saved so far is kept, and the next backup continues from there."
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }

        // Quit once the backup has stopped and recorded itself (after the current batch).
        model.coordinator.stop()
        Task {
            await model.coordinator.waitUntilFinished()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// How the app was started.
enum LaunchMode: Equatable {
    case normal
    /// Hosting the unit tests (MailReserveTests): stay inert, touch nothing real.
    case unitTests
    /// Launched by the UI tests with -uiTesting: demo mail server, temporary folders.
    case uiTests

    static let current: LaunchMode = {
        let process = ProcessInfo.processInfo
        if process.environment["XCTestConfigurationFilePath"] != nil { return .unitTests }
        #if DEBUG
        if process.arguments.contains("-uiTesting") { return .uiTests }
        #endif
        return .normal
    }()

    func makeEnvironment() -> AppEnvironment {
        switch self {
        case .normal:
            do {
                return try .live()
            } catch {
                fatalError("MailReserve can't open its folder in Application Support: \(error)")
            }
        case .unitTests, .uiTests:
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("MailReserveApp-\(UUID().uuidString)", isDirectory: true)
            #if DEBUG
            let server = DemoMailServer.sample()
            if ProcessInfo.processInfo.arguments.contains("-uiTestingBackedUp") { server.folders[0].messages += [DemoMailServer.newsletter, DemoMailServer.invoice] }
            return .sandboxed(in: directory, makeService: { _, password in server.service(password: password) })
            #else
            return .sandboxed(in: directory, makeService: { _, _ in
                preconditionFailure("No mail servers in tests of a Release build")
            })
            #endif
        }
    }
}
