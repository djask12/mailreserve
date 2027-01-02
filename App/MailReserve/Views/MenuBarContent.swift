// MenuBarContent.swift — the menu under the MailReserve icon in the menu bar: what's happening now
// (or how the last backup went, a skipped or failed try, and when the next one is due),
// Open MailReserve, Back Up Now / Stop, Settings and Quit.

import AppKit
import MailReserveKit
import SwiftUI

struct MenuBarContent: View {
    let model: AppModel
    let openMainWindow: () -> Void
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
        if !model.coordinator.isRunning, let next = model.nextBackup {
            Text(next)
        }
        if let note = model.searchNote {
            Text(note)
        }
        if let hint = model.setupHint {
            Text(hint)
        }

        Divider()

        Button("Open MailReserve", action: openMainWindow)
            .keyboardShortcut("o")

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

    /// A time coming up: "today at 02:00", "tomorrow at 02:00", or "Fri 5 Dec at 02:00".
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow at \(time)"
        }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}
