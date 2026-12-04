// ScheduleState.swift — what happened the last time the app tried to back up, kept in
// schedule-state.json in MailReserve's support folder (not in config.json: it changes after every
// run, and the user never edits it). ScheduleDecision reads it to tell whether a backup is due.

import Foundation

public struct ScheduleState: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// The backup finished (possibly with some messages to retry next time).
        case completed
        /// The user pressed Stop. Counts as done for this period.
        case stopped
        /// The provider kept saying "try again later".
        case pausedByProvider
        /// The backup failed (no network, wrong password, archive locked by another run, ...).
        case failed
        /// It didn't start: the backup folder wasn't available (an unmounted drive or NAS), or another
        /// backup (the CLI) was using the archive. Tried again at the next check.
        case skipped

        /// How a finished run counts for scheduling.
        public init(_ status: RunStatus) {
            switch status {
            case .succeeded, .completedWithErrors: self = .completed
            case .stopped: self = .stopped
            case .pausedByProvider: self = .pausedByProvider
            case .running, .failed: self = .failed
            }
        }
    }

    /// The last backup that completed or was stopped.
    public var lastCompletedAt: Date?
    /// The last time a backup was tried, whatever happened.
    public var lastAttemptAt: Date?
    public var lastOutcome: Outcome?
    /// Plain-English detail for failures and skips, for the menu ("The backup folder isn't available...").
    public var lastMessage: String?
    /// The scheduled slot whose skip was already written to the activity log, so a NAS that stays
    /// unmounted all night is logged once, not every 15 minutes.
    public var skipLoggedForSlot: Date?

    public init() {}

    /// Records an attempt. Completed and stopped runs also move `lastCompletedAt`.
    public mutating func record(_ outcome: Outcome, at date: Date, message: String? = nil) {
        lastAttemptAt = date
        lastOutcome = outcome
        lastMessage = message
        if outcome == .completed || outcome == .stopped {
            lastCompletedAt = date
            skipLoggedForSlot = nil
        }
    }
}

/// Reads and writes schedule-state.json.
public struct ScheduleStateStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// ~/Library/Application Support/MailReserve/schedule-state.json on macOS.
    public static func defaultStore() throws -> ScheduleStateStore {
        ScheduleStateStore(fileURL: try SupportDirectory.url().appendingPathComponent("schedule-state.json"))
    }

    /// An empty state when the file is missing or unreadable: the worst case is one extra backup,
    /// which is better than scheduling stopping for good over a damaged file.
    public func load() -> ScheduleState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL), let state = try? decoder.decode(ScheduleState.self, from: data) else {
            return ScheduleState()
        }
        return state
    }

    public func save(_ state: ScheduleState) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: fileURL, options: .atomic)
    }
}
