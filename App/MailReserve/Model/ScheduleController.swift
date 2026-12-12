// ScheduleController.swift — runs scheduled backups. At launch, every ~15 minutes and soon after the
// Mac wakes, it asks ScheduleDecision whether a backup is due and, if so, starts one through the
// BackupCoordinator. Everything else follows from that:
//   - a backup missed while the Mac slept or was off runs at the first check after it's back;
//   - a skipped backup (backup folder not mounted, or the CLI busy with the archive) is still due, so
//     the next check, 15 minutes later, tries again; the coordinator logs the skip once per slot;
//   - a failed one waits an hour (ScheduleDecision.retryAfterFailure) before the next try;
//   - if one keeps not happening, the coordinator posts a notification (MissedBackupAlert), so at launch
//     this asks macOS for permission to notify (macOS only shows that question once).
// config.json and schedule-state.json are read afresh at every check, so changes made in Settings or
// with the CLI apply straight away.

import Foundation
import MailReserveKit

@MainActor
final class ScheduleController {
    private let environment: AppEnvironment
    private let coordinator: BackupCoordinator
    private(set) var isStarted = false
    /// Asking macOS for permission to notify, started at launch (tests wait for it).
    private(set) var permissionRequest: Task<Void, Never>?

    /// Called after every check (the menu refreshes its "Next backup" line then).
    var onCheck: (@MainActor () -> Void)?

    init(environment: AppEnvironment, coordinator: BackupCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
    }

    /// Starts checking: once now, then on every scheduler tick and wake.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        environment.scheduler.start { [weak self] in
            Task { @MainActor in self?.check() }
        }
        if let schedule = try? environment.configStore.load().schedule, schedule.isEnabled {
            environment.activityLog.write("MailReserve started; automatic backups: \(schedule.summary)", at: environment.now())
            let notifier = environment.notifier
            permissionRequest = Task { await notifier.requestPermission() }
        }
        check()
    }

    func stop() {
        environment.scheduler.stop()
        isStarted = false
    }

    /// Starts a scheduled backup if one is due and nothing stands in the way. Returns the decision.
    @discardableResult
    func check() -> ScheduleDecision {
        defer { onCheck?() }
        // An unreadable config.json (say, from a newer MailReserve) means no schedule; the menu
        // already shows the problem.
        guard let config = try? environment.configStore.load() else { return .off }
        let decision = ScheduleDecision.evaluate(config.schedule, state: environment.scheduleStateStore.load(), now: environment.now())
        // Not set up yet: nothing to back up. The menu says what's missing; don't fill the log with failures.
        // A manual backup in progress: it counts for this slot when it completes.
        if case .due(let slot) = decision, !config.accounts.isEmpty, config.destination != nil, !coordinator.isRunning {
            coordinator.start(.scheduled(slot: slot))
        }
        return decision
    }

    // MARK: Describing the schedule

    /// One line for the menu and the Schedule tab: when the next backup happens, or why it's waiting.
    static func describe(_ decision: ScheduleDecision, state: ScheduleState, now: Date) -> String {
        switch decision {
        case .off:
            return "Automatic backups are off."
        case .notDue(let next):
            return "Next backup: \(Formatting.when(next, now: now))"
        case .due(let slot):
            if state.lastOutcome == .skipped, let attempt = state.lastAttemptAt, attempt >= slot {
                return "A backup is due but couldn't start; trying again every 15 minutes."
            }
            return "A backup is due; it starts within 15 minutes."
        case .waitingAfterFailure(let until):
            return "The last backup failed; trying again \(Formatting.when(until, now: now))."
        }
    }
}
