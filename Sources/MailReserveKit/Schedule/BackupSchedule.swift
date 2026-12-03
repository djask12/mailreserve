// BackupSchedule.swift — when automatic backups should run, as saved in config.json. The app runs
// them; this file only describes the choice. Two kinds:
//   - daily: once a day, at or soon after `hour` o'clock (local time);
//   - interval: every `everyHours` hours, counted from the last completed backup.

import Foundation

public struct BackupSchedule: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case daily
        case interval
    }

    public var isEnabled: Bool
    public var kind: Kind
    /// Daily: the hour of the day, 0-23.
    public var hour: Int
    /// Interval: hours between backups, 1-24.
    public var everyHours: Int
    /// When the schedule was last switched on or changed. Nothing before this counts as missed, so
    /// turning on "daily at 2:00" in the afternoon doesn't start a backup straight away.
    public var enabledAt: Date

    public init(isEnabled: Bool = true, kind: Kind, hour: Int = 2, everyHours: Int = 6, enabledAt: Date) {
        self.isEnabled = isEnabled
        self.kind = kind
        self.hour = min(max(hour, 0), 23)
        self.everyHours = min(max(everyHours, 1), 24)
        self.enabledAt = enabledAt
    }

    public static func daily(at hour: Int, enabledAt: Date) -> BackupSchedule {
        BackupSchedule(kind: .daily, hour: hour, enabledAt: enabledAt)
    }

    public static func every(_ hours: Int, enabledAt: Date) -> BackupSchedule {
        BackupSchedule(kind: .interval, everyHours: hours, enabledAt: enabledAt)
    }

    /// "Daily around 02:00" or "Every 6 hours".
    public var summary: String {
        switch kind {
        case .daily: return String(format: "Daily around %02d:00", hour)
        case .interval: return everyHours == 1 ? "Every hour" : "Every \(everyHours) hours"
        }
    }
}
