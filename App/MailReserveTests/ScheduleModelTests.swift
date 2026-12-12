// ScheduleModelTests.swift — the Schedule tab: switching automatic backups on, off and between daily
// and every few hours (saved to config.json and noted in activity.log), the "Next backup" line,
// asking to notify and the warning when notifications are off, and Open at Login including macOS
// asking for approval.

import MailReserveKit
import ServiceManagement
import XCTest
@testable import MailReserve

@MainActor
final class ScheduleModelTests: XCTestCase {
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!

    func testSwitchingOnSavesADailySchedule() throws {
        let sandbox = TestSandbox()
        let noon = self.noon
        sandbox.environment.now = { noon }
        var changes = 0
        let model = ScheduleModel(environment: sandbox.environment, onChange: { changes += 1 })
        model.load()
        XCTAssertFalse(model.isEnabled)
        XCTAssertEqual(model.kind, .daily)
        XCTAssertEqual(model.hour, 2)
        XCTAssertEqual(model.nextText, "Automatic backups are off.")

        model.isEnabled = true
        model.save()
        let schedule = try XCTUnwrap(try sandbox.environment.configStore.load().schedule)
        XCTAssertEqual(schedule, .daily(at: 2, enabledAt: noon), "switched on now, so 02:00 this morning doesn't count as missed")
        XCTAssertTrue(model.nextText.hasPrefix("Next backup: tomorrow at "), model.nextText)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(1).first?.hasSuffix("Automatic backups set: Daily around 02:00") ?? false)

        model.save()
        XCTAssertEqual(changes, 1, "nothing changed, nothing saved")
        XCTAssertEqual(sandbox.environment.activityLog.recentLines(10).count, 1)

        model.hour = 14
        model.save()
        XCTAssertEqual(try sandbox.environment.configStore.load().schedule?.hour, 14)
        XCTAssertTrue(model.nextText.hasPrefix("Next backup: today at "), model.nextText)
    }

    func testSwitchingOnAsksToNotifyOnce() async throws {
        let sandbox = TestSandbox()
        let model = ScheduleModel(environment: sandbox.environment)
        model.load()
        await model.loadNotificationPermission()
        XCTAssertEqual(model.notifications, .notAsked)

        model.isEnabled = true
        model.save()
        await model.permissionRequest?.value
        XCTAssertEqual(sandbox.notifier.requests, 1)
        XCTAssertEqual(model.notifications, .allowed)
        XCTAssertNil(model.notificationsNote)

        model.hour = 4
        model.save()
        await model.permissionRequest?.value
        XCTAssertEqual(sandbox.notifier.requests, 1, "only when switched on, not on every change")
    }

    func testWarnsWhenNotificationsAreOff() async throws {
        let sandbox = TestSandbox()
        sandbox.notifier.setPermission(.denied)
        let model = ScheduleModel(environment: sandbox.environment)
        model.load()
        await model.loadNotificationPermission()
        XCTAssertNil(model.notificationsNote, "automatic backups are off: nothing to warn about")

        model.isEnabled = true
        model.save()
        await model.permissionRequest?.value
        XCTAssertEqual(model.notifications, .denied)
        XCTAssertEqual(model.notificationsNote, "Notifications are off for MailReserve, so you won't be told when a scheduled backup doesn't run.")
        model.openNotificationSettings()
        XCTAssertEqual(sandbox.notifier.timesSettingsOpened, 1)
    }

    func testEveryFewHoursAndSwitchingOff() throws {
        let sandbox = TestSandbox()
        try sandbox.setUpAccountAndDestination()
        let model = ScheduleModel(environment: sandbox.environment)
        model.load()
        model.isEnabled = true
        model.kind = .interval
        model.everyHours = 4
        model.save()
        let config = try sandbox.environment.configStore.load()
        XCTAssertEqual(config.schedule?.summary, "Every 4 hours")
        XCTAssertEqual(config.accounts.map(\.email), [TestSandbox.email], "other settings are kept")
        XCTAssertNotNil(config.destination)

        model.isEnabled = false
        model.save()
        XCTAssertEqual(try sandbox.environment.configStore.load().schedule?.isEnabled, false)
        XCTAssertEqual(model.nextText, "Automatic backups are off.")
        XCTAssertTrue(sandbox.environment.activityLog.recentLines(1).first?.hasSuffix("Automatic backups switched off") ?? false)

        // Reopening the tab shows what's saved, kind and interval included.
        let reopened = ScheduleModel(environment: sandbox.environment)
        reopened.load()
        XCTAssertFalse(reopened.isEnabled)
        XCTAssertEqual(reopened.kind, .interval)
        XCTAssertEqual(reopened.everyHours, 4)
    }

    func testOpenAtLoginWaitsForApproval() {
        let sandbox = TestSandbox()
        let loginItem = InMemoryLoginItem(requiresApproval: true)
        sandbox.environment.loginItem = loginItem
        let model = ScheduleModel(environment: sandbox.environment)
        model.load()
        XCTAssertFalse(model.opensAtLogin)
        XCTAssertNil(model.loginItemNote)

        model.isEnabled = true
        XCTAssertEqual(model.loginItemNote, "Without this, automatic backups stop after a restart until you open MailReserve.")

        model.setOpensAtLogin(true)
        XCTAssertTrue(model.opensAtLogin)
        XCTAssertEqual(model.loginItem, .needsApproval)
        XCTAssertEqual(model.loginItemNote, "macOS needs your OK: in System Settings > General > Login Items, switch MailReserve on.")
        model.openLoginItemsSettings()
        XCTAssertEqual(loginItem.timesSettingsOpened, 1)

        loginItem.approve()
        model.load()
        XCTAssertEqual(model.loginItem, .on)
        XCTAssertNil(model.loginItemNote)

        model.setOpensAtLogin(false)
        XCTAssertEqual(model.loginItem, .off)
    }

    func testLoginItemStatesFromMacOS() {
        XCTAssertEqual(SystemLoginItem.state(for: .enabled), .on)
        XCTAssertEqual(SystemLoginItem.state(for: .requiresApproval), .needsApproval)
        XCTAssertEqual(SystemLoginItem.state(for: .notRegistered), .off)
        XCTAssertEqual(SystemLoginItem.state(for: .notFound), .unavailable)
    }
}
