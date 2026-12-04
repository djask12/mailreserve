// BackupCoordinator.swift — runs backups for the app, one at a time, whether started by the user
// (Run now) or by the schedule. It turns the engine's progress updates into a status line for the
// menu, handles Stop, and records every attempt:
//   - schedule-state.json (ScheduleState): what happened, so the schedule knows when to try again;
//   - activity.log: scheduled backups and skips (a skip is logged once per scheduled slot, so a NAS
//     that stays unmounted all night doesn't fill the log).
// The backup itself runs off the main thread; everything here runs on the main actor.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class BackupCoordinator {
    enum Trigger: Equatable, Sendable {
        /// Run now, from the menu.
        case manual
        /// The schedule; `slot` identifies the period it is for (see ScheduleDecision).
        case scheduled(slot: Date)

        var isScheduled: Bool { self != .manual }
    }

    /// The backup in progress.
    struct Running: Equatable {
        var trigger: Trigger
        var startedAt: Date
        /// The account being backed up, once known.
        var account: String?
        /// "Connecting to imap.gmail.com...", "INBOX: 1,200 of 48,000 new", ...
        var status: String
        var isStopping = false
    }

    /// The most recent attempt in this session.
    struct Finished: Equatable {
        var trigger: Trigger
        var finishedAt: Date
        var outcome: ScheduleState.Outcome
        /// "12 new messages", "Stopped after 100 new...", "The backup folder isn't available...".
        var summary: String
    }

    private(set) var running: Running?
    private(set) var lastFinished: Finished?
    var isRunning: Bool { running != nil }

    /// Called on the main actor after each attempt (the app refreshes its menu then).
    var onFinish: (@MainActor (Finished) -> Void)?

    private let environment: AppEnvironment
    private var coordinatorTask: Task<Void, Never>?
    private var backupTask: Task<BackupReport, Error>?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    /// Starts a backup. Returns false (and does nothing) if one is already running.
    @discardableResult
    func start(_ trigger: Trigger) -> Bool {
        guard coordinatorTask == nil else { return false }
        running = Running(trigger: trigger, startedAt: environment.now(), status: "Starting...")
        coordinatorTask = Task { await self.perform(trigger) }
        return true
    }

    /// Asks the running backup to stop. It stops after the current batch (at most 100 messages);
    /// everything saved so far is kept, and the next backup continues from there.
    func stop() {
        guard running != nil else { return }
        running?.isStopping = true
        running?.status = "Stopping after the current batch..."
        backupTask?.cancel()
    }

    /// Waits until the current backup, if any, has finished and been recorded.
    func waitUntilFinished() async {
        await coordinatorTask?.value
    }

    // MARK: Running a backup

    private func perform(_ trigger: Trigger) async {
        // Tell macOS a backup is under way: no App Nap slowing it down, and no idle sleep in the middle
        // of a 2 a.m. run (the display may still sleep).
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Backing up mail")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let result = await runBackup(trigger)
        let finished = Finished(trigger: trigger, finishedAt: environment.now(), outcome: result.outcome, summary: result.summary)
        record(finished)
        lastFinished = finished
        running = nil
        coordinatorTask = nil
        backupTask = nil
        onFinish?(finished)
    }

    private func runBackup(_ trigger: Trigger) async -> (outcome: ScheduleState.Outcome, summary: String) {
        var config: AppConfig
        do {
            config = try environment.configStore.load()
        } catch {
            return (.failed, "Couldn't read the settings: \(error)")
        }
        // If the backup folder moved (renamed, or the NAS share came back under another /Volumes name),
        // follow it and save the new path for next time. Off the main thread: it touches the disk.
        let current = config
        if let followed = await Task.detached(operation: { DestinationBookmark.followed(current) }).value {
            if followed.destination != config.destination, let path = followed.destination {
                environment.activityLog.write("The backup folder moved; now using \(path)", at: environment.now())
            }
            config = followed
            try? environment.configStore.save(followed)
        }

        // The engine's progress callback runs off the main thread; a stream delivers the updates
        // here in order.
        let (updates, continuation) = AsyncStream.makeStream(of: BackupProgress.self)
        let runner = BackupRunner(
            config: config,
            credentials: trigger.isScheduled ? environment.unattendedCredentials : environment.credentials,
            supportDirectory: environment.supportDirectory,
            makeService: environment.makeService,
            retryPolicy: environment.retryPolicy,
            progress: { continuation.yield($0) },
            now: environment.now
        )
        // Detached: the backup does file and database work, which must not run on the main thread.
        let work = Task.detached {
            defer { continuation.finish() }
            return try await runner.run()
        }
        backupTask = work
        if running?.isStopping == true { work.cancel() }  // Stop pressed before the backup began

        for await update in updates {
            show(update)
        }
        do {
            return Self.describe(try await work.value)
        } catch let error as BackupError {
            return Self.describe(error)
        } catch {
            return (.failed, String(describing: error))
        }
    }

    private func show(_ update: BackupProgress) {
        guard var current = running, !current.isStopping else { return }
        switch update {
        case .connecting(let account, let host):
            current.account = account
            current.status = "Connecting to \(host)..."
        case .folder(let account, let name, let position, let count, _):
            current.account = account
            current.status = count > 1 ? "\(name) (folder \(position) of \(count))" : name
        case .downloaded(_, let folder, let done, let total):
            current.status = "\(folder): \(done.formatted()) of \(total.formatted()) new"
        case .retrying(_, let message):
            current.status = message
        }
        running = current
    }

    // MARK: Describing and recording the result

    static func describe(_ report: BackupReport) -> (outcome: ScheduleState.Outcome, summary: String) {
        let added = report.messagesAdded
        let new = added == 1 ? "1 new message" : "\(added.formatted()) new messages"
        switch report.status {
        case .succeeded:
            return (.completed, new)
        case .stopped:
            return (.stopped, "Stopped after \(new). The next backup continues from there.")
        case .pausedByProvider:
            return (.pausedByProvider, "Paused after \(new): the provider asked to try again later.")
        case .completedWithErrors, .failed, .running:
            let problem = report.accounts.lazy.compactMap { outcome -> String? in
                if case .failed(let message) = outcome.result { return "\(outcome.email): \(message)" }
                return nil
            }.first ?? "some messages couldn't be saved and will be retried next time"
            return (ScheduleState.Outcome(report.status), "\(new); \(problem)")
        }
    }

    static func describe(_ error: BackupError) -> (outcome: ScheduleState.Outcome, summary: String) {
        switch error {
        case .destinationUnavailable(let status):
            return (.skipped, status.message)
        case .noDestination:
            return (.failed, "Choose a backup folder in Settings.")
        case .noAccounts:
            return (.failed, "Add an account in Settings.")
        case .alreadyRunning:
            // Another backup (usually `mailreserve backup` in Terminal) has the archive. Like a missing
            // folder, this is a skip: the schedule tries again at its next check, not an hour later.
            return (.skipped, error.description)
        case .unknownAccount:
            return (.failed, error.description)
        }
    }

    /// "finished", "stopped", ... for the activity log.
    static func verb(_ outcome: ScheduleState.Outcome) -> String {
        switch outcome {
        case .completed: return "finished"
        case .stopped: return "stopped"
        case .pausedByProvider: return "paused"
        case .failed: return "failed"
        case .skipped: return "skipped"
        }
    }

    private func record(_ finished: Finished) {
        var state = environment.scheduleStateStore.load()
        state.record(finished.outcome, at: finished.finishedAt, message: finished.outcome == .completed ? nil : finished.summary)

        if case .scheduled(let slot) = finished.trigger {
            if finished.outcome == .skipped {
                if state.skipLoggedForSlot != slot {
                    environment.activityLog.write("Scheduled backup skipped: \(finished.summary)", at: finished.finishedAt)
                    state.skipLoggedForSlot = slot
                }
            } else {
                environment.activityLog.write("Scheduled backup \(Self.verb(finished.outcome)): \(finished.summary)", at: finished.finishedAt)
            }
        }

        do {
            try environment.scheduleStateStore.save(state)
        } catch {
            environment.activityLog.write("Couldn't save the schedule state: \(error)", at: finished.finishedAt)
        }
    }
}
