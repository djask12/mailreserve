// MissedBackupAlert.swift — decides when to tell the user, with a macOS notification, that a
// scheduled backup didn't happen, and what the notification says. Pure logic, so every case is
// unit-tested; the app posts the notification.
//
// Why: in the M2 test week a NAS share dropped and three nightly backups were skipped without anyone
// noticing (the menu bar icon was the only sign). The rules:
//   - Only scheduled backups alert. A backup started by hand shows its result in front of the user.
//   - A problem that may sort itself out (the backup folder isn't available, or the provider asked to
//     wait) alerts only if it lasts `grace` from the first try that hit it. Not from the slot time: a
//     Mac that sleeps through 02:00 wakes hours later, and its NAS share often needs a minute to return.
//   - A failure that needs the user (wrong password, Keychain refused, settings unreadable) alerts at once.
//   - At most one alert per slot: a NAS that stays missing for days gives one alert a day.
//   - "Another backup is already running" (usually `mailreserve backup` in Terminal) never alerts:
//     the mail is being backed up, just not by the app.

import Foundation

public enum MissedBackupAlert {
    public enum Problem: Equatable, Sendable {
        /// The backup didn't run but may still run by itself at a later check: the backup folder isn't
        /// available (an unmounted drive or NAS share), or the provider asked to try again later.
        case notRunYet
        /// It failed in a way that needs the user: a login or Keychain problem, an account that couldn't
        /// be backed up at all, unreadable settings.
        case failed
    }

    /// How long a `notRunYet` problem may last before the user is told.
    public static let grace: TimeInterval = 3600

    /// Records a problem with a scheduled attempt for `slot` in `state` and says whether to notify now.
    /// When it returns true it has already marked the slot as notified; the caller posts the alert.
    public static func noteProblem(_ problem: Problem, slot: Date, now: Date, state: inout ScheduleState) -> Bool {
        // Keep counting from the first problem for this slot; a new slot starts afresh.
        var missed = MissedSlot(slot: slot, since: now)
        if let existing = state.missed, existing.slot == slot {
            missed = existing
        }
        defer { state.missed = missed }
        guard !missed.notified else { return false }
        switch problem {
        case .failed:
            break
        case .notRunYet:
            guard now >= missed.since.addingTimeInterval(grace) else { return false }
        }
        missed.notified = true
        return true
    }

    /// The notification's title and text. `summary` is the attempt's one-line result, as in the menu
    /// and activity.log ("The backup folder isn't available. Is the drive or NAS share mounted?").
    public static func message(for problem: Problem, summary: String) -> (title: String, body: String) {
        switch problem {
        case .notRunYet:
            return ("A scheduled backup hasn't run", "\(summary) MailReserve keeps trying and backs up as soon as it can.")
        case .failed:
            return ("A scheduled backup failed", "\(summary) Open MailReserve from the menu bar for details.")
        }
    }
}
