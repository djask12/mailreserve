// ScheduleDecision.swift — decides whether a scheduled backup is due right now. A pure function of
// the schedule, what happened last time and the clock, so every case is unit-tested. The app asks it
// every 15 minutes, at launch and when the Mac wakes; that is how a backup missed while the Mac was
// asleep or off runs soon after it wakes.
//
// Each period has a "slot": the moment the backup became due.
//   - daily at H: the latest H:00 at or before now (H:00 today, or yesterday if it's not H yet);
//   - every N hours: N hours after the last completed backup.
// A slot is done once a backup completes (or is stopped by the user) after it.

import Foundation

public enum ScheduleDecision: Equatable, Sendable {
    /// No schedule, or it is switched off.
    case off
    /// Nothing to do until `next`.
    case notDue(next: Date)
    /// A backup is due for `slot`.
    case due(slot: Date)
    /// The last try for this slot failed; try again at `until`.
    case waitingAfterFailure(until: Date)

    /// How long to wait after a failed or paused backup before trying again within the same slot.
    public static let retryAfterFailure: TimeInterval = 3600

    public static func evaluate(_ schedule: BackupSchedule?, state: ScheduleState, now: Date, calendar: Calendar = .current) -> ScheduleDecision {
        guard let schedule, schedule.isEnabled else { return .off }
        // Nothing before the schedule was switched on counts as missed.
        let baseline = max(state.lastCompletedAt ?? .distantPast, schedule.enabledAt)

        let slot: Date
        switch schedule.kind {
        case .daily:
            slot = latestDailySlot(atOrBefore: now, hour: schedule.hour, calendar: calendar)
            guard baseline < slot else {
                return .notDue(next: nextDailySlot(after: now, hour: schedule.hour, calendar: calendar))
            }
        case .interval:
            slot = baseline.addingTimeInterval(TimeInterval(schedule.everyHours) * 3600)
            guard slot <= now else { return .notDue(next: slot) }
        }

        // A failure for this slot waits an hour. A skip (backup folder missing) does not: the next
        // check tries again, so the backup runs soon after the drive or NAS is back.
        if let outcome = state.lastOutcome, outcome == .failed || outcome == .pausedByProvider,
           let attempt = state.lastAttemptAt, attempt >= slot {
            let retryAt = attempt.addingTimeInterval(retryAfterFailure)
            if now < retryAt { return .waitingAfterFailure(until: retryAt) }
        }
        return .due(slot: slot)
    }

    /// H:00 on the day of `day`. On the night clocks go forward and H:00 doesn't exist, the calendar
    /// gives the next valid time (3:00 instead of 2:00).
    static func dailySlot(onDayOf day: Date, hour: Int, calendar: Calendar) -> Date {
        let midnight = calendar.startOfDay(for: day)
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: midnight)
            ?? midnight.addingTimeInterval(TimeInterval(hour) * 3600)
    }

    static func latestDailySlot(atOrBefore now: Date, hour: Int, calendar: Calendar) -> Date {
        let today = dailySlot(onDayOf: now, hour: hour, calendar: calendar)
        if today <= now { return today }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86_400)
        return dailySlot(onDayOf: yesterday, hour: hour, calendar: calendar)
    }

    static func nextDailySlot(after now: Date, hour: Int, calendar: Calendar) -> Date {
        let today = dailySlot(onDayOf: now, hour: hour, calendar: calendar)
        if today > now { return today }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        return dailySlot(onDayOf: tomorrow, hour: hour, calendar: calendar)
    }
}
