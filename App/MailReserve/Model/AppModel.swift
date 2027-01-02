// AppModel.swift — the app's state as the menu bar shows it: the settings (config.json), the last
// backup recorded in the archive's index, what the schedule last tried and when it runs next, the
// backup coordinator and the schedule controller.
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
    let schedule: ScheduleController
    let searchIndex: SearchIndexController
    /// Folder lists the Folders tab already fetched; kept while the app runs (FolderListCache).
    let folderLists = FolderListCache()

    private(set) var config = AppConfig()
    /// Set when config.json can't be read (for example, written by a newer MailReserve).
    private(set) var configError: String?
    /// The newest backup in the archive's index (including ones run from the CLI).
    private(set) var lastRun: RunRecord?
    /// Why there is no `lastRun`: "No backups yet.", "The backup folder isn't available...".
    private(set) var historyNote: String?
    private(set) var scheduleState = ScheduleState()
    /// When the state above was last read; "Next backup: today at 02:00" is relative to it.
    private(set) var checkedAt = Date()

    init(environment: AppEnvironment) {
        self.environment = environment
        coordinator = BackupCoordinator(environment: environment)
        schedule = ScheduleController(environment: environment, coordinator: coordinator)
        searchIndex = SearchIndexController(environment: environment, coordinator: coordinator)
        coordinator.onStart = { [weak self] in self?.searchIndex.stop() }
        coordinator.onFinish = { [weak self] _ in
            self?.updateSearch()
            Task { await self?.refresh() }
        }
        // Every check (about every 15 minutes) re-reads the small local files, so "Next backup: today
        // at 02:00" never goes stale overnight. The backup folder isn't touched here.
        schedule.onCheck = { [weak self] in
            self?.reloadSchedule()
            self?.searchIndex.start()
        }
    }

    /// Makes new mail searchable. If indexing is still winding down for the backup that just ended, a
    /// fresh start follows once it has.
    private func updateSearch() {
        Task {
            await searchIndex.waitUntilFinished()
            searchIndex.start()
        }
    }

    /// Re-reads config.json, the schedule state and the last backup.
    func refresh() async {
        reloadSchedule()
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

    /// Re-reads config.json and the schedule state (both small local files).
    func reloadSchedule() {
        reloadConfig()
        scheduleState = environment.scheduleStateStore.load()
        checkedAt = environment.now()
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

    /// "Preparing search: 120,000 of 336,035", while that's going on.
    var searchNote: String? {
        searchIndex.progress.map { "Preparing search: \($0.indexed.formatted()) of \($0.total.formatted())" }
    }

    /// "Next backup: today at 02:00", "Automatic backups are off.", ... Nothing until set up.
    var nextBackup: String? {
        guard setupHint == nil else { return nil }
        let decision = ScheduleDecision.evaluate(config.schedule, state: scheduleState, now: checkedAt)
        return ScheduleController.describe(decision, state: scheduleState, now: checkedAt)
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
