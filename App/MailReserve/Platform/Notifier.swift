// Notifier.swift — macOS notifications, used to say that a scheduled backup didn't happen (the rules
// are MissedBackupAlert's). The real adapter uses UNUserNotificationCenter; macOS asks the user once
// whether MailReserve may send notifications. Tests use RecordingNotifier, so they never post a real
// notification or show that question.

import AppKit
import Foundation
import UserNotifications

enum NotificationPermission: Equatable, Sendable {
    /// macOS hasn't asked the user yet.
    case notAsked
    case allowed
    /// Switched off in System Settings > Notifications (or "Don't Allow" was clicked).
    case denied
}

protocol Notifier: Sendable {
    func permission() async -> NotificationPermission
    /// Shows macOS's "Allow notifications?" question if it hasn't been answered yet.
    func requestPermission() async
    /// Posts the missed-backup notification, replacing an earlier one still on screen.
    func post(title: String, body: String)
    /// Removes the missed-backup notification from Notification Center (once backups work again).
    func removeDelivered()
    /// Opens System Settings > Notifications at MailReserve.
    func openSystemSettings()
}

/// The real thing. Also the notification center's delegate, so a notification shows as a banner even
/// when MailReserve happens to be the active app (macOS hides them by default then).
final class SystemNotifier: NSObject, Notifier, UNUserNotificationCenterDelegate, @unchecked Sendable {
    // @unchecked: no stored state of its own; UNUserNotificationCenter is safe to use from any thread.

    /// One identifier for every missed-backup alert: a newer one replaces the older one.
    static let identifier = "missed-backup"

    private var center: UNUserNotificationCenter { .current() }

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func permission() async -> NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        case .authorized, .provisional, .ephemeral: return .allowed
        @unknown default: return .allowed
        }
    }

    func requestPermission() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
    }

    func removeDelivered() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }

    func openSystemSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)") {
            NSWorkspace.shared.open(url)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

/// Remembers what would have been posted. `answer` is what the user "clicks" when asked.
final class RecordingNotifier: Notifier, @unchecked Sendable {
    // @unchecked: every property is only touched while holding `lock`.
    struct Posted: Equatable {
        var title: String
        var body: String
    }

    private let lock = NSLock()
    private var current: NotificationPermission
    private let answer: NotificationPermission
    private var _posted: [Posted] = []
    private var _requests = 0
    private var _removals = 0
    private var _settingsOpened = 0

    init(permission: NotificationPermission = .notAsked, answer: NotificationPermission = .allowed) {
        current = permission
        self.answer = answer
    }

    var posted: [Posted] { lock.withLock { _posted } }
    var requests: Int { lock.withLock { _requests } }
    var removals: Int { lock.withLock { _removals } }
    var timesSettingsOpened: Int { lock.withLock { _settingsOpened } }

    func permission() async -> NotificationPermission { lock.withLock { current } }

    func requestPermission() async {
        lock.withLock {
            _requests += 1
            if current == .notAsked { current = answer }
        }
    }

    func post(title: String, body: String) {
        lock.withLock { _posted.append(Posted(title: title, body: body)) }
    }

    func removeDelivered() {
        lock.withLock { _removals += 1 }
    }

    func openSystemSettings() {
        lock.withLock { _settingsOpened += 1 }
    }

    /// The user changed it in System Settings.
    func setPermission(_ permission: NotificationPermission) {
        lock.withLock { current = permission }
    }
}
