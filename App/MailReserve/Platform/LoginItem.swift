// LoginItem.swift — "Open MailReserve at login", so scheduled backups keep running after a restart.
// The real adapter uses macOS's SMAppService (System Settings > General > Login Items). macOS may
// want the user to approve the item there first; the Schedule tab explains this and opens the page.
// Tests use InMemoryLoginItem, so they never change the Mac's real login items.

import Foundation
import ServiceManagement

enum LoginItemState: Equatable, Sendable {
    case off
    case on
    /// Registered, but switched off in System Settings (or not yet approved there).
    case needsApproval
    /// macOS can't find the app to register (for example, run from a disk image).
    case unavailable
}

protocol LoginItem: Sendable {
    var state: LoginItemState { get }
    func setEnabled(_ enabled: Bool) throws
    /// Opens System Settings > General > Login Items.
    func openSystemSettings()
}

/// The app itself as a login item (SMAppService.mainApp).
struct SystemLoginItem: LoginItem {
    var state: LoginItemState {
        Self.state(for: SMAppService.mainApp.status)
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func state(for status: SMAppService.Status) -> LoginItemState {
        switch status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notFound: return .unavailable
        case .notRegistered: return .off
        @unknown default: return .off
        }
    }
}

/// A login item that only remembers its state. `requiresApproval` makes it behave like a Mac where
/// the user hasn't yet allowed it in System Settings.
final class InMemoryLoginItem: LoginItem, @unchecked Sendable {
    // @unchecked: every property is only touched while holding `lock`.
    private let lock = NSLock()
    private var current: LoginItemState = .off
    private var requiresApproval: Bool
    private var settingsOpened = 0

    init(requiresApproval: Bool = false) {
        self.requiresApproval = requiresApproval
    }

    var state: LoginItemState { lock.withLock { current } }
    var timesSettingsOpened: Int { lock.withLock { settingsOpened } }

    func setEnabled(_ enabled: Bool) throws {
        lock.withLock { current = enabled ? (requiresApproval ? .needsApproval : .on) : .off }
    }

    func openSystemSettings() {
        lock.withLock { settingsOpened += 1 }
    }

    /// The user switched it on in System Settings.
    func approve() {
        lock.withLock {
            requiresApproval = false
            if current == .needsApproval { current = .on }
        }
    }
}
