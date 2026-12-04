// AppModel.swift — the app's state as the menu bar shows it: the settings (config.json), the last
// backup recorded in the archive's index, what the schedule last tried, and the backup coordinator.
//
// config.json is shared with the CLI, so it is re-read before each backup and whenever the menu or
// Settings refreshes: accounts added with `mailreserve account add` simply show up.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class AppModel {
    let environment: AppEnvironment
    let coordinator: BackupCoordinator

    private(set) var config = AppConfig()
    /// Set when config.json can't be read (for example, written by a newer MailReserve).
    private(set) var configError: String?
    /// The newest backup in the archive's index (including ones run from the CLI).
    private(set) var lastRun: RunRecord?
    /// Why there is no `lastRun`: "No backups yet.", "The backup folder isn't available...".
    private(set) var historyNote: String?
    private(set) var scheduleState = ScheduleState()

    init(environment: AppEnvironment) {
        self.environment = environment
        coordinator = BackupCoordinator(environment: environment)
        coordinator.onFinish = { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    /// Re-reads config.json, the schedule state and the last backup.
    func refresh() async {
        reloadConfig()
        scheduleState = environment.scheduleStateStore.load()
        let config = self.config
        let support = environment.supportDirectory
        // Off the main thread: checking a NAS folder can block for a long time if the share hangs.
        let history = await Task.detached { () -> Result<RunHistory.Result, Error> in
            Result { try RunHistory.recent(config: config, supportDirectory: support, limit: 1, includeErrors: false) }
        }.value
        switch history {
        case .success(.runs(let runs)):
            lastRun = runs.first?.run
            historyNote = nil
        case .success(.noBackups), .success(.noDestination):
            lastRun = nil
            historyNote = "No backups yet."
        case .success(.destinationUnavailable):
            lastRun = nil
            historyNote = DestinationStatus.missing(volumeLikelyUnmounted: true).message
        case .failure(let error):
            lastRun = nil
            historyNote = "Couldn't read the backup history: \(error)"
        }
    }

    func reloadConfig() {
        do {
            config = try environment.configStore.load()
            configError = nil
        } catch {
            configError = String(describing: error)
        }
    }

    // MARK: What the menu shows

    /// What's missing before a backup can run, if anything.
    var setupHint: String? {
        if let configError { return configError }
        if config.accounts.isEmpty { return "Add an account in Settings to start." }
        if config.destination == nil { return "Choose a backup folder in Settings." }
        return nil
    }

    /// The last attempt, when it failed or was skipped and is newer than the last recorded backup.
    var lastProblem: String? {
        guard let outcome = scheduleState.lastOutcome, [.failed, .skipped, .pausedByProvider].contains(outcome),
              let at = scheduleState.lastAttemptAt else { return nil }
        if let lastRun, lastRun.startedAt > at { return nil }
        return scheduleState.lastMessage
    }

    /// True when something needs a look: the last attempt had a problem, or the last backup did.
    var needsAttention: Bool {
        if setupHint != nil || lastProblem != nil { return true }
        guard let status = lastRun?.status else { return false }
        return [.completedWithErrors, .failed, .pausedByProvider].contains(status)
    }

    /// SF Symbol for the menu bar: busy, needs attention, or all good.
    var menuBarSymbol: String {
        if coordinator.isRunning { return "arrow.triangle.2.circlepath" }
        if needsAttention { return "exclamationmark.triangle" }
        return "archivebox"
    }
}
