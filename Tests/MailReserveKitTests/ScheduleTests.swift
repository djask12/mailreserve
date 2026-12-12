// ScheduleTests.swift — automatic backups: the schedule saved in config.json, what happened last
// time (schedule-state.json), the decision "is a backup due now?", and the activity log.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

/// Dates in a fixed time zone with daylight saving, so the tests behave the same on every machine.
private enum Clock {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    /// Local New York time.
    static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}

@Suite("BackupSchedule")
struct BackupScheduleTests {
    @Test("hours are kept in range and the summary reads naturally")
    func clampAndSummary() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(BackupSchedule.daily(at: 2, enabledAt: start).summary == "Daily around 02:00")
        #expect(BackupSchedule.daily(at: 30, enabledAt: start).hour == 23)
        #expect(BackupSchedule.daily(at: -1, enabledAt: start).hour == 0)
        #expect(BackupSchedule.every(6, enabledAt: start).summary == "Every 6 hours")
        #expect(BackupSchedule.every(0, enabledAt: start).summary == "Every hour")
        #expect(BackupSchedule.every(48, enabledAt: start).everyHours == 24)
    }

    @Test("saved in config.json; a config without one loads with no schedule")
    func savedInConfig() throws {
        let home = try TemporaryDirectory()
        let store = ConfigStore(fileURL: home.url.appendingPathComponent("config.json"))
        var config = AppConfig()
        #expect(config.schedule == nil)
        config.schedule = .daily(at: 3, enabledAt: Date(timeIntervalSince1970: 1_000))
        try store.save(config)
        #expect(try store.load().schedule == config.schedule)
    }
}

@Suite("ScheduleState")
struct ScheduleStateTests {
    @Test("run statuses map to scheduling outcomes")
    func outcomes() {
        #expect(ScheduleState.Outcome(.succeeded) == .completed)
        #expect(ScheduleState.Outcome(.completedWithErrors) == .completed)
        #expect(ScheduleState.Outcome(.stopped) == .stopped)
        #expect(ScheduleState.Outcome(.pausedByProvider) == .pausedByProvider)
        #expect(ScheduleState.Outcome(.failed) == .failed)
        #expect(ScheduleState.Outcome(.running) == .failed)
    }

    @Test("only completed and stopped runs move lastCompletedAt; they also clear the logged skip")
    func record() {
        var state = ScheduleState()
        let t1 = Date(timeIntervalSince1970: 100), t2 = Date(timeIntervalSince1970: 200), t3 = Date(timeIntervalSince1970: 300)
        state.skipLoggedForSlot = t1
        state.record(.skipped, at: t1, message: "The backup folder isn't available.")
        #expect(state.lastCompletedAt == nil && state.lastOutcome == .skipped && state.skipLoggedForSlot == t1)
        #expect(state.lastMessage == "The backup folder isn't available.")
        state.record(.completed, at: t2)
        #expect(state.lastCompletedAt == t2 && state.lastMessage == nil && state.skipLoggedForSlot == nil)
        state.record(.failed, at: t3, message: "no network")
        #expect(state.lastCompletedAt == t2 && state.lastAttemptAt == t3)
        state.record(.stopped, at: t3)
        #expect(state.lastCompletedAt == t3)
    }

    @Test("the store round-trips, and a missing or damaged file loads as empty")
    func store() throws {
        let home = try TemporaryDirectory()
        let store = ScheduleStateStore(fileURL: home.url.appendingPathComponent("nested/schedule-state.json"))
        #expect(store.load() == ScheduleState())
        var state = ScheduleState()
        state.record(.completed, at: Date(timeIntervalSince1970: 1_700_000_000))
        try store.save(state)
        #expect(store.load() == state)
        try Data("not json".utf8).write(to: store.fileURL)
        #expect(store.load() == ScheduleState())
    }
    @Test("a schedule-state.json written before missed-backup alerts still loads")
    func oldFileLoads() throws {
        let home = try TemporaryDirectory()
        let store = ScheduleStateStore(fileURL: home.url.appendingPathComponent("schedule-state.json"))
        let old = """
        {"lastAttemptAt":"2026-12-11T08:14:26Z","lastCompletedAt":"2026-12-11T08:14:26Z","lastOutcome":"completed"}
        """
        try Data(old.utf8).write(to: store.fileURL)
        let state = store.load()
        #expect(state.lastOutcome == .completed && state.missed == nil)
        #expect(state.lastCompletedAt == Date(timeIntervalSince1970: 1_796_976_866))
    }

    @Test("a completed or stopped run closes the missed slot; a failure keeps it")
    func recordClosesMissedSlot() {
        var state = ScheduleState()
        let slot = Date(timeIntervalSince1970: 1_000)
        state.missed = MissedSlot(slot: slot, since: slot, notified: true)
        state.record(.failed, at: slot.addingTimeInterval(60), message: "no network")
        #expect(state.missed?.notified == true)
        state.record(.stopped, at: slot.addingTimeInterval(120))
        #expect(state.missed == nil)
        state.missed = MissedSlot(slot: slot, since: slot)
        state.record(.completed, at: slot.addingTimeInterval(180))
        #expect(state.missed == nil)
    }
}

@Suite("MissedBackupAlert")
struct MissedBackupAlertTests {
    let night = Clock.at(2026, 12, 6, 2)

    func minutes(_ m: Double, after date: Date) -> Date { date.addingTimeInterval(m * 60) }

    @Test("a missing backup folder alerts once, an hour after the first skipped try")
    func skipWaitsForGrace() {
        var state = ScheduleState()
        let firstTry = minutes(14, after: night)
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: firstTry, state: &state))
        #expect(state.missed == MissedSlot(slot: night, since: firstTry))
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: minutes(59, after: firstTry), state: &state))
        #expect(MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: minutes(60, after: firstTry), state: &state))
        #expect(state.missed?.notified == true)
        #expect(state.missed?.since == firstTry, "still counted from the first try")
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: minutes(75, after: firstTry), state: &state), "once per slot")
        #expect(!MissedBackupAlert.noteProblem(.failed, slot: night, now: minutes(90, after: firstTry), state: &state), "even if it then fails")
    }

    @Test("the next night's slot alerts again")
    func nextSlotAlertsAgain() {
        var state = ScheduleState()
        _ = MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: night, state: &state)
        #expect(MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: minutes(60, after: night), state: &state))
        let nextNight = Clock.at(2026, 12, 7, 2)
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: nextNight, now: minutes(14, after: nextNight), state: &state))
        #expect(state.missed == MissedSlot(slot: nextNight, since: minutes(14, after: nextNight)))
        #expect(MissedBackupAlert.noteProblem(.notRunYet, slot: nextNight, now: minutes(74, after: nextNight), state: &state))
    }

    @Test("a Mac that slept through the slot gets the full grace after it wakes")
    func graceCountsFromFirstTry() {
        var state = ScheduleState()
        let wake = Clock.at(2026, 12, 6, 9)  // seven hours after the slot
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: wake, state: &state))
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: minutes(15, after: wake), state: &state))
    }

    @Test("a failure that needs the user alerts at once, once per slot")
    func failureAlertsAtOnce() {
        var state = ScheduleState()
        #expect(MissedBackupAlert.noteProblem(.failed, slot: night, now: minutes(14, after: night), state: &state))
        #expect(!MissedBackupAlert.noteProblem(.failed, slot: night, now: minutes(74, after: night), state: &state))
    }

    @Test("a backup that completes in between starts the count again")
    func completedInBetween() {
        var state = ScheduleState()
        _ = MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: night, state: &state)
        state.record(.completed, at: minutes(30, after: night))
        #expect(!MissedBackupAlert.noteProblem(.notRunYet, slot: night, now: minutes(70, after: night), state: &state))
        #expect(state.missed?.since == minutes(70, after: night))
    }

    @Test("the notification text")
    func message() {
        let skipped = MissedBackupAlert.message(for: .notRunYet, summary: "The backup folder isn't available. Is the drive or NAS share mounted?")
        #expect(skipped.title == "A scheduled backup hasn't run")
        #expect(skipped.body == "The backup folder isn't available. Is the drive or NAS share mounted? MailReserve keeps trying and backs up as soon as it can.")
        let failed = MissedBackupAlert.message(for: .failed, summary: "0 new messages; a@b.com: rejected the login.")
        #expect(failed.title == "A scheduled backup failed")
        #expect(failed.body == "0 new messages; a@b.com: rejected the login. Open MailReserve from the menu bar for details.")
    }
}

@Suite("ScheduleDecision")
struct ScheduleDecisionTests {
    let calendar = Clock.calendar

    func decide(_ schedule: BackupSchedule?, _ state: ScheduleState = ScheduleState(), at now: Date) -> ScheduleDecision {
        ScheduleDecision.evaluate(schedule, state: state, now: now, calendar: calendar)
    }

    func completed(at date: Date) -> ScheduleState {
        var state = ScheduleState()
        state.record(.completed, at: date)
        return state
    }

    @Test("no schedule or a switched-off one is off")
    func off() {
        #expect(decide(nil, at: Clock.at(2026, 12, 3, 2)) == .off)
        var schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 1, 12))
        schedule.isEnabled = false
        #expect(decide(schedule, at: Clock.at(2026, 12, 3, 2)) == .off)
    }

    @Test("daily: switching it on in the afternoon waits for the night")
    func dailyFirstNight() {
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 2, 15))
        #expect(decide(schedule, at: Clock.at(2026, 12, 2, 15, 1)) == .notDue(next: Clock.at(2026, 12, 3, 2)))
        #expect(decide(schedule, at: Clock.at(2026, 12, 3, 1, 59)) == .notDue(next: Clock.at(2026, 12, 3, 2)))
        #expect(decide(schedule, at: Clock.at(2026, 12, 3, 2)) == .due(slot: Clock.at(2026, 12, 3, 2)))
    }

    @Test("daily: done once a backup completes after the slot, due again the next night")
    func dailyDoneThenNext() {
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 1, 15))
        let state = completed(at: Clock.at(2026, 12, 3, 2, 10))
        #expect(decide(schedule, state, at: Clock.at(2026, 12, 3, 23)) == .notDue(next: Clock.at(2026, 12, 4, 2)))
        #expect(decide(schedule, state, at: Clock.at(2026, 12, 4, 2, 5)) == .due(slot: Clock.at(2026, 12, 4, 2)))
    }

    @Test("daily: a night missed while the Mac was asleep runs when it wakes, once")
    func dailyMissedWhileAsleep() {
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 1, 15))
        let state = completed(at: Clock.at(2026, 12, 2, 2, 5))
        // Asleep from 23:00 on the 2nd until 08:30 on the 4th: one backup on waking, for the 4th's slot.
        #expect(decide(schedule, state, at: Clock.at(2026, 12, 4, 8, 30)) == .due(slot: Clock.at(2026, 12, 4, 2)))
        let after = completed(at: Clock.at(2026, 12, 4, 8, 40))
        #expect(decide(schedule, after, at: Clock.at(2026, 12, 4, 9)) == .notDue(next: Clock.at(2026, 12, 5, 2)))
    }

    @Test("a backup run by hand after the slot counts for that night")
    func manualRunCounts() {
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 1, 15))
        #expect(decide(schedule, completed(at: Clock.at(2026, 12, 3, 1, 59)), at: Clock.at(2026, 12, 3, 2)) == .due(slot: Clock.at(2026, 12, 3, 2)), "before the slot: still due")
        #expect(decide(schedule, completed(at: Clock.at(2026, 12, 3, 7)), at: Clock.at(2026, 12, 3, 8)) == .notDue(next: Clock.at(2026, 12, 4, 2)))
    }

    @Test("every N hours: counted from the last completed backup, or from switching it on")
    func interval() {
        let schedule = BackupSchedule.every(6, enabledAt: Clock.at(2026, 12, 2, 9))
        #expect(decide(schedule, at: Clock.at(2026, 12, 2, 14)) == .notDue(next: Clock.at(2026, 12, 2, 15)))
        #expect(decide(schedule, at: Clock.at(2026, 12, 2, 15)) == .due(slot: Clock.at(2026, 12, 2, 15)))
        let state = completed(at: Clock.at(2026, 12, 2, 15, 20))
        #expect(decide(schedule, state, at: Clock.at(2026, 12, 2, 16)) == .notDue(next: Clock.at(2026, 12, 2, 21, 20)))
        #expect(decide(schedule, state, at: Clock.at(2026, 12, 3, 9)) == .due(slot: Clock.at(2026, 12, 2, 21, 20)), "missed periods run once")
    }

    @Test("a failure or pause waits an hour before trying again; a skip tries again at once")
    func failureBackoff() {
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 1, 15))
        for outcome in [ScheduleState.Outcome.failed, .pausedByProvider] {
            var state = ScheduleState()
            state.record(outcome, at: Clock.at(2026, 12, 3, 2, 1), message: "x")
            #expect(decide(schedule, state, at: Clock.at(2026, 12, 3, 2, 30)) == .waitingAfterFailure(until: Clock.at(2026, 12, 3, 3, 1)))
            #expect(decide(schedule, state, at: Clock.at(2026, 12, 3, 3, 1)) == .due(slot: Clock.at(2026, 12, 3, 2)))
        }
        var skipped = ScheduleState()
        skipped.record(.skipped, at: Clock.at(2026, 12, 3, 2, 1), message: "not mounted")
        #expect(decide(schedule, skipped, at: Clock.at(2026, 12, 3, 2, 16)) == .due(slot: Clock.at(2026, 12, 3, 2)))
    }

    @Test("a failure from an earlier slot doesn't delay this one")
    func oldFailure() {
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 12, 1, 15))
        var state = completed(at: Clock.at(2026, 12, 2, 2, 5))
        state.record(.failed, at: Clock.at(2026, 12, 3, 1, 30), message: "x")  // a manual run before the slot
        #expect(decide(schedule, state, at: Clock.at(2026, 12, 3, 2)) == .due(slot: Clock.at(2026, 12, 3, 2)))
    }

    @Test("clocks going forward: 02:00 doesn't exist, the backup is due at 03:00 that night")
    func springForward() {
        // 2026-03-08 in New York: 01:59 EST is followed by 03:00 EDT.
        let schedule = BackupSchedule.daily(at: 2, enabledAt: Clock.at(2026, 3, 1, 12))
        let state = completed(at: Clock.at(2026, 3, 7, 2, 5))
        let slot = ScheduleDecision.latestDailySlot(atOrBefore: Clock.at(2026, 3, 8, 4), hour: 2, calendar: calendar)
        #expect(calendar.component(.hour, from: slot) == 3 && calendar.component(.day, from: slot) == 8)
        #expect(decide(schedule, state, at: Clock.at(2026, 3, 8, 1, 30)) == .notDue(next: slot))
        #expect(decide(schedule, state, at: Clock.at(2026, 3, 8, 4)) == .due(slot: slot))
    }

    @Test("clocks going back: 01:00 happens twice, the backup runs once")
    func fallBack() {
        // 2026-11-01 in New York: 01:00-01:59 happens twice (EDT, then EST).
        let schedule = BackupSchedule.daily(at: 1, enabledAt: Clock.at(2026, 10, 1, 12))
        let firstOne = Clock.at(2026, 11, 1, 1)  // the first 01:00
        #expect(decide(schedule, completed(at: Clock.at(2026, 10, 31, 1, 5)), at: firstOne) == .due(slot: firstOne))
        let done = completed(at: firstOne.addingTimeInterval(600))
        let secondOne = firstOne.addingTimeInterval(3600)  // 01:00 again, an hour later
        #expect(decide(schedule, done, at: secondOne.addingTimeInterval(60)) == .notDue(next: Clock.at(2026, 11, 2, 1)))
    }
}

@Suite("ActivityLog")
struct ActivityLogTests {
    @Test("appends timestamped lines and returns the most recent ones")
    func append() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(fileURL: home.url.appendingPathComponent("nested/activity.log"))
        #expect(log.recentLines(5).isEmpty)
        log.write("Scheduled backup skipped: the backup folder isn't available.", at: Date(timeIntervalSince1970: 0))
        log.write("Schedule turned on: Daily around 02:00", at: Date(timeIntervalSince1970: 60))
        #expect(log.recentLines(5) == [
            "1970-01-01T00:00:00Z Scheduled backup skipped: the backup folder isn't available.",
            "1970-01-01T00:01:00Z Schedule turned on: Daily around 02:00",
        ])
        #expect(log.recentLines(1).count == 1)
    }

    @Test("rotates to activity.log.1 when it gets too big, keeping one old file")
    func rotation() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(fileURL: home.url.appendingPathComponent("activity.log"), maxBytes: 100)
        for n in 1...6 { log.write("event number \(n) with some padding", at: Date(timeIntervalSince1970: 0)) }
        let size = try FileManager.default.attributesOfItem(atPath: log.fileURL.path)[.size] as? Int ?? 0
        #expect(size <= 100)
        #expect(FileManager.default.fileExists(atPath: log.previousFileURL.path))
        #expect(log.recentLines(10).last?.hasSuffix("event number 6 with some padding") == true)
        #expect(home.relativeContents() == ["activity.log", "activity.log.1"])
    }
}
