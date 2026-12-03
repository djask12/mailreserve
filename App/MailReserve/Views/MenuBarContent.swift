// MenuBarContent.swift — the menu under the MailReserve icon in the menu bar: what's happening now
// (or how the last backup went), Back Up Now / Stop, Settings and Quit.

import AppKit
import MailReserveKit
import SwiftUI

struct MenuBarContent: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Plain Text items appear as greyed-out lines at the top of the menu.
        if let running = model.coordinator.running {
            Text(running.account.map { "Backing up \($0)" } ?? "Backing up...")
            Text(running.status)
        } else if let lastRun = model.lastRun {
            Text("Last backup \(Formatting.relative(lastRun.startedAt)): \(lastRun.status.displayName), \(lastRun.messagesAdded.formatted()) new")
        } else if let note = model.historyNote {
            Text(note)
        }
        if !model.coordinator.isRunning, let problem = model.lastProblem {
            Text("Last try: \(problem)")
        }
        if let hint = model.setupHint {
            Text(hint)
        }

        Divider()

        if let running = model.coordinator.running {
            Button("Stop Backup") { model.coordinator.stop() }
                .disabled(running.isStopping)
        } else {
            Button("Back Up Now") { model.coordinator.start(.manual) }
                .disabled(model.setupHint != nil)
        }

        Divider()

        Button("Settings...") {
            // A menu bar app isn't frontmost; bring it forward so the window doesn't open behind others.
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Button("Open Backup Folder") {
            if let destination = model.config.destination {
                NSWorkspace.shared.open(URL(fileURLWithPath: destination, isDirectory: true))
            }
        }
        .disabled(model.config.destination == nil)

        Divider()

        Button("Quit MailReserve") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

enum Formatting {
    /// "5 minutes ago", "yesterday".
    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    /// "3 Dec 2026 at 02:04".
    static func full(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
