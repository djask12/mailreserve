// BackgroundScheduler.swift — wakes the app up to ask "is a backup due?": roughly every 15 minutes
// while it runs, and shortly after the Mac wakes from sleep. It never decides anything itself; the
// ScheduleController does (with ScheduleDecision), so the scheduler stays a thin, swappable adapter:
//   - SystemBackgroundScheduler: the real one (NSBackgroundActivityScheduler + NSWorkspace wake);
//   - ManualBackgroundScheduler: checks only when a test calls `fire()`.

import AppKit
import Foundation

protocol BackgroundScheduler: Sendable {
    /// Starts calling `check` (on any thread) until `stop()`. Starting again replaces the old `check`.
    func start(check: @escaping @Sendable () -> Void)
    func stop()
}

/// macOS's own scheduler for repeating background work. It may shift a check by a few minutes
/// (`tolerance`) to save energy, which doesn't matter for a nightly backup. While the Mac sleeps
/// nothing runs at all, so wake is watched separately.
final class SystemBackgroundScheduler: BackgroundScheduler, @unchecked Sendable {
    // @unchecked: `activity` and `wakeObserver` are only touched while holding `lock`.
    static let interval: TimeInterval = 15 * 60
    static let tolerance: TimeInterval = 5 * 60

    private let identifier: String
    private let wakeCenter: NotificationCenter
    private let wakeDelay: Duration
    private let lock = NSLock()
    private var activity: NSBackgroundActivityScheduler?
    private var wakeObserver: (any NSObjectProtocol)?

    /// `wakeDelay`: right after waking, Wi-Fi and network shares usually aren't back yet; checking a
    /// minute later avoids logging a skip that would sort itself out on its own.
    init(
        identifier: String = "com.mailreserve.app.backup-check",
        wakeCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        wakeDelay: Duration = .seconds(60)
    ) {
        self.identifier = identifier
        self.wakeCenter = wakeCenter
        self.wakeDelay = wakeDelay
    }

    deinit {
        stop()
    }

    func start(check: @escaping @Sendable () -> Void) {
        stop()
        let activity = NSBackgroundActivityScheduler(identifier: identifier)
        activity.repeats = true
        activity.interval = Self.interval
        activity.tolerance = Self.tolerance
        activity.qualityOfService = .utility
        // The check itself takes a moment (the backup it may start runs separately), so there is no
        // point in honouring `shouldDefer` here: report "finished" straight away.
        activity.schedule { completion in
            check()
            completion(.finished)
        }

        let delay = wakeDelay
        let observer = wakeCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            Task {
                try? await Task.sleep(for: delay)
                check()
            }
        }
        lock.withLock {
            self.activity = activity
            wakeObserver = observer
        }
    }

    func stop() {
        let (activity, observer) = lock.withLock {
            defer {
                self.activity = nil
                wakeObserver = nil
            }
            return (self.activity, wakeObserver)
        }
        activity?.invalidate()
        if let observer { wakeCenter.removeObserver(observer) }
    }
}

/// Checks only when told to. Used by tests and UI tests, so they never schedule real background work.
final class ManualBackgroundScheduler: BackgroundScheduler, @unchecked Sendable {
    // @unchecked: `check` is only touched while holding `lock`.
    private let lock = NSLock()
    private var check: (@Sendable () -> Void)?

    var isStarted: Bool { lock.withLock { check != nil } }

    func start(check: @escaping @Sendable () -> Void) {
        lock.withLock { self.check = check }
    }

    func stop() {
        lock.withLock { check = nil }
    }

    /// One tick, as if 15 minutes had passed or the Mac had woken up.
    func fire() {
        lock.withLock { check }?()
    }
}
