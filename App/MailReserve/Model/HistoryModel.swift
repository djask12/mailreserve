// HistoryModel.swift — the History tab in Settings: recent backups with their errors (from the
// archive's index, so CLI backups appear too) and the scheduler's activity log.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class HistoryModel {
    private(set) var runs: [RunSummary] = []
    /// Shown instead of the list when there are no runs to show.
    private(set) var note: String?
    /// Activity log lines, newest first.
    private(set) var activity: [String] = []
    private(set) var isLoading = false

    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func load(limit: Int = 25) async {
        isLoading = true
        defer { isLoading = false }
        let environment = self.environment
        // Off the main thread: reading the NAS folder or the index can be slow.
        let (history, lines) = await Task.detached { () -> (Result<RunHistory.Result, Error>, [String]) in
            let history = Result {
                try RunHistory.recent(config: try environment.configStore.load(), supportDirectory: environment.supportDirectory, limit: limit)
            }
            return (history, environment.activityLog.recentLines(100))
        }.value

        activity = lines.reversed()
        switch history {
        case .success(.runs(let summaries)):
            runs = summaries
            note = nil
        case .success(.noDestination):
            runs = []
            note = "No backup folder chosen yet."
        case .success(.noBackups):
            runs = []
            note = "No backups yet."
        case .success(.destinationUnavailable):
            runs = []
            note = "The backup folder isn't available, so its history can't be read. Is the drive or NAS share mounted?"
        case .failure(let error):
            runs = []
            note = "Couldn't read the backup history: \(error)"
        }
    }
}
