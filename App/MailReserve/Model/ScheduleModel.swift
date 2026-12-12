// ScheduleModel.swift — the Schedule tab in Settings: automatic backups on or off, daily around an
// hour or every few hours (saved to config.json as `schedule`), when the next one runs, and "Open
// MailReserve at login" (without it, the schedule stops after a restart until the app is opened), and
// a warning when notifications are off (then a backup that keeps not happening goes unnoticed).

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class ScheduleModel {
    var isEnabled = false
    var kind: BackupSchedule.Kind = .daily
    /// Daily: the hour, 0-23.
    var hour = 2
    /// Every few hours: 1-24.
    var everyHours = 6

    /// "Next backup: today at 02:00", "Automatic backups are off.", ...
    private(set) var nextText = ""
    private(set) var loginItem: LoginItemState = .off
    /// Whether macOS lets MailReserve post notifications ("a scheduled backup hasn't run").
    private(set) var notifications: NotificationPermission = .notAsked
    /// Asking macOS for permission to notify, started when automatic backups are switched on.
    private(set) var permissionRequest: Task<Void, Never>?
    private(set) var error: String?

    private let environment: AppEnvironment
    private let onChange: @MainActor () -> Void

    init(environment: AppEnvironment, onChange: @escaping @MainActor () -> Void = {}) {
        self.environment = environment
        self.onChange = onChange
    }

    /// Shows what is saved (config.json may have changed since) and the login item's current state
    /// (the user may have approved it in System Settings meanwhile).
    func load() {
        do {
            let schedule = try environment.configStore.load().schedule
            isEnabled = schedule?.isEnabled ?? false
            kind = schedule?.kind ?? .daily
            hour = schedule?.hour ?? 2
            everyHours = schedule?.everyHours ?? 6
            error = nil
            updateNextText(schedule)
        } catch {
            self.error = "Couldn't read the settings: \(error)"
        }
        loginItem = environment.loginItem.state
    }

    /// Saves the controls to config.json, if they changed. A change counts as switching the schedule
    /// on afresh (`enabledAt`), so it never sets off a backup straight away.
    func save() {
        do {
            var config = try environment.configStore.load()
            let now = environment.now()
            let schedule = BackupSchedule(isEnabled: isEnabled, kind: kind, hour: hour, everyHours: everyHours, enabledAt: now)
            let saved = config.schedule
            guard !Self.sameChoice(saved, schedule) else { return }

            // Re-read just above, so changes made with the CLI meanwhile are kept.
            config.schedule = schedule
            try environment.configStore.save(config)
            if schedule.isEnabled {
                environment.activityLog.write("Automatic backups set: \(schedule.summary)", at: now)
                if saved?.isEnabled != true {
                    permissionRequest = Task {
                        await environment.notifier.requestPermission()
                        await loadNotificationPermission()
                    }
                }
            } else if saved?.isEnabled == true {
                environment.activityLog.write("Automatic backups switched off", at: now)
            }
            error = nil
            updateNextText(schedule)
            onChange()
        } catch {
            self.error = "Couldn't save the schedule: \(error)"
        }
    }

    // MARK: Open at login

    var opensAtLogin: Bool {
        loginItem == .on || loginItem == .needsApproval
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            try environment.loginItem.setEnabled(enabled)
            error = nil
        } catch {
            self.error = "Couldn't change Open at Login: \(error.localizedDescription)"
        }
        loginItem = environment.loginItem.state
    }

    /// What to do about the login item, if anything.
    var loginItemNote: String? {
        switch loginItem {
        case .on:
            return nil
        case .needsApproval:
            return "macOS needs your OK: in System Settings > General > Login Items, switch MailReserve on."
        case .unavailable:
            return "macOS can't add MailReserve as a login item from here. Move MailReserve to your Applications folder and open it from there."
        case .off:
            return isEnabled ? "Without this, automatic backups stop after a restart until you open MailReserve." : nil
        }
    }

    func openLoginItemsSettings() {
        environment.loginItem.openSystemSettings()
    }

    // MARK: Notifications

    func loadNotificationPermission() async {
        notifications = await environment.notifier.permission()
    }

    /// Shown while automatic backups are on but macOS won't let MailReserve notify.
    var notificationsNote: String? {
        guard isEnabled, notifications == .denied else { return nil }
        return "Notifications are off for MailReserve, so you won't be told when a scheduled backup doesn't run."
    }

    func openNotificationSettings() {
        environment.notifier.openSystemSettings()
    }

    // MARK: Helpers

    private func updateNextText(_ schedule: BackupSchedule?) {
        let state = environment.scheduleStateStore.load()
        let now = environment.now()
        nextText = ScheduleController.describe(ScheduleDecision.evaluate(schedule, state: state, now: now), state: state, now: now)
    }

    /// The same choice, whenever it was made.
    private static func sameChoice(_ saved: BackupSchedule?, _ new: BackupSchedule) -> Bool {
        guard let saved else { return !new.isEnabled && new.kind == .daily && new.hour == 2 && new.everyHours == 6 }
        return saved.isEnabled == new.isEnabled && saved.kind == new.kind && saved.hour == new.hour && saved.everyHours == new.everyHours
    }
}
