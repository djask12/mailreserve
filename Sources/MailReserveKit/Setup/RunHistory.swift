// RunHistory.swift — the most recent backups and their errors, read from the archive's local index.
// Shared by `mailreserve runs` and the app's menu and History settings.

import Foundation

public struct RunSummary: Equatable, Sendable {
    public var run: RunRecord
    public var errors: [RunErrorRecord]
}

public enum RunHistory {
    public enum Result: Equatable, Sendable {
        case noDestination
        /// The backup folder isn't there (often an unmounted drive or NAS). Its index can't be found
        /// without it, because the archive's ID is stored in the folder.
        case destinationUnavailable
        case noBackups
        case runs([RunSummary])
    }

    /// The `limit` most recent runs, newest first, with their errors if `includeErrors` is set.
    public static func recent(config: AppConfig, supportDirectory: URL, limit: Int = 10, includeErrors: Bool = true) throws -> Result {
        guard let destination = config.destination else { return .noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return .destinationUnavailable }
        guard let marker = try ArchiveMarker.open(at: root) else { return .noBackups }
        let indexURL = marker.indexURL(supportDirectory: supportDirectory)
        // Don't create an empty index just to read it.
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return .noBackups }

        let index = try IndexStore(url: indexURL)
        let runs = try index.runs(limit: limit)
        guard !runs.isEmpty else { return .noBackups }
        return .runs(try runs.map { run in
            let errors = try includeErrors ? run.id.map { try index.errors(runID: $0) } ?? [] : []
            return RunSummary(run: run, errors: errors)
        })
    }
}

extension RunStatus {
    /// Plain-English status, as shown by `mailreserve runs` and the app.
    public var displayName: String {
        switch self {
        case .running: return "running or interrupted"
        case .succeeded: return "succeeded"
        case .completedWithErrors: return "finished with errors"
        case .pausedByProvider: return "paused by the provider"
        case .failed: return "failed"
        case .stopped: return "stopped"
        }
    }
}
