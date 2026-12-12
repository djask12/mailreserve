// TestSandbox.swift — a throwaway app environment for the app's unit tests: temporary folders, an
// in-memory password store and the demo mail server (INBOX 3 messages, Sent 1, Spam 1 by default).

import Foundation
import MailReserveKit
@testable import MailReserve

final class TestSandbox: @unchecked Sendable {
    static let email = "demo@yahoo.com"

    let directory: URL
    let server: DemoMailServer
    let credentials = InMemoryCredentialStore()
    var environment: AppEnvironment

    init(inboxCount: Int = 3) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MailReserveAppTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let server = DemoMailServer.sample(inboxCount: inboxCount)
        self.server = server
        environment = .sandboxed(in: directory, credentials: credentials, makeService: { _, password in
            server.service(password: password)
        })
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    var archive: URL { directory.appendingPathComponent("archive", isDirectory: true) }

    /// What `mailreserve account add` + `destination set` would leave behind: one Yahoo account with
    /// the demo password, and a prepared archive folder.
    func setUpAccountAndDestination() throws {
        var config = try environment.configStore.load()
        try config.add(AccountConfig(email: Self.email, provider: .yahoo))
        _ = try DestinationSetup.prepare(archive)
        config.setDestination(archive.path)
        try environment.configStore.save(config)
        try credentials.setPassword(DemoMailServer.password, for: Self.email)
    }

    /// Points the destination at a NAS share that isn't mounted.
    func useUnmountedDestination() throws {
        var config = try environment.configStore.load()
        config.setDestination("/Volumes/MailReserveTest-\(UUID().uuidString)/Mail")
        try environment.configStore.save(config)
    }

    /// The notifications the app would have posted.
    var notifier: RecordingNotifier { environment.notifier as! RecordingNotifier }

    /// Makes the sandbox's clock `clock`, which the test moves forward by hand.
    func use(_ clock: TestClock) {
        environment.now = { clock.now }
    }

    func emlFiles() -> [String] {
        let enumerator = FileManager.default.enumerator(at: archive, includingPropertiesForKeys: nil)
        return (enumerator?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []).filter { $0.hasSuffix(".eml") }
    }
}

/// A clock that only moves when the test says so.
final class TestClock: @unchecked Sendable {
    // @unchecked: `current` is only touched while holding `lock`.
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    var now: Date { lock.withLock { current } }

    func advance(minutes: Double) {
        lock.withLock { current = current.addingTimeInterval(minutes * 60) }
    }
}
