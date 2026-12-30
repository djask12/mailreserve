// ResilienceTests.swift — retry timing, which errors are worth retrying, and the archive lock.

import Foundation
import MailReserveTestSupport
import NIOCore
import NIOSSL
import Testing
@testable import MailReserveKit

@Suite("RetryPolicy")
struct RetryPolicyTests {
    let policy = RetryPolicy(maxRetries: 6, throttleDelay: .seconds(60), networkDelay: .seconds(10), maxDelay: .seconds(900), jitter: 0)

    @Test("waits double up to the cap")
    func backoff() {
        #expect((1...6).map { policy.delay(for: .throttled, attempt: $0) } == [60, 120, 240, 480, 900, 900].map { Duration.seconds($0) })
        #expect((1...4).map { policy.delay(for: .network, attempt: $0) } == [10, 20, 40, 80].map { Duration.seconds($0) })
        #expect(policy.delay(for: .network, attempt: 50) == .seconds(900))
    }

    @Test("jitter adds at most its fraction")
    func jitter() {
        var jittery = policy
        jittery.jitter = 0.2
        #expect(jittery.delay(for: .throttled, attempt: 1, random: 0) == .seconds(60))
        #expect(jittery.delay(for: .throttled, attempt: 1, random: 1) == .seconds(72))
    }

    @Test("the standard policy: six retries, a minute for throttling, ten seconds for the network")
    func standard() {
        #expect(RetryPolicy.standard.maxRetries == 6)
        #expect(RetryPolicy.standard.delay(for: .throttled, attempt: 1, random: 0) == .seconds(60))
        #expect(RetryPolicy.never.maxRetries == 0)
    }

    @Test("what gets retried, and how patiently")
    func classification() {
        #expect(TransientError.classify(IMAPError.throttled("later")) == .throttled)
        #expect(TransientError.classify(IMAPError.connectionClosed(nil)) == .network)
        #expect(TransientError.classify(ChannelError.ioOnClosedChannel) == .network)
        #expect(TransientError.classify(IOError(errnoCode: 54, reason: "read")) == .network)
        #expect(TransientError.classify(NIOSSLError.uncleanShutdown) == .network)
        #expect(TransientError.classify(IMAPError.authenticationFailed("no")) == nil)
        #expect(TransientError.classify(IMAPError.commandFailed(command: "LIST", response: "no")) == nil)
        #expect(TransientError.classify(NIOSSLError.handshakeFailed(.sslError([]))) == nil, "certificate problems are never retried")
        #expect(TransientError.classify(CocoaError(.fileWriteNoPermission)) == nil)
    }

    @Test("waits are described in words", arguments: [
        (Duration.seconds(1), "1 second"), (.seconds(45), "45 seconds"), (.seconds(120), "2 minutes"), (.seconds(900), "15 minutes"),
    ])
    func spoken(_ duration: Duration, _ expected: String) {
        #expect(duration.spokenLength == expected)
    }
}

@Suite("ArchiveLock")
struct ArchiveLockTests {
    func writeLock(_ directory: TemporaryDirectory, pid: Int32, host: String, startedAt: String) throws {
        let json = #"{"pid": \#(pid), "host": "\#(host)", "startedAt": "\#(startedAt)"}"#
        try Data(json.utf8).write(to: directory.url.appendingPathComponent(ArchiveLock.fileName))
    }

    @Test("one holder at a time; released when done")
    func exclusive() throws {
        let directory = try TemporaryDirectory()
        let lock = try ArchiveLock.acquire(at: directory.url)
        #expect(throws: ArchiveLockError.self) { try ArchiveLock.acquire(at: directory.url) }
        lock.release()
        lock.release()  // twice is fine
        let again = try ArchiveLock.acquire(at: directory.url)
        again.release()
        #expect(!FileManager.default.fileExists(atPath: again.url.path))
    }

    @Test("dropping the lock releases it")
    func deinitReleases() throws {
        let directory = try TemporaryDirectory()
        do { _ = try ArchiveLock.acquire(at: directory.url) }
        _ = try ArchiveLock.acquire(at: directory.url)
    }

    @Test("a lock left by a process that died on this Mac is taken over")
    func deadProcess() throws {
        let directory = try TemporaryDirectory()
        try writeLock(directory, pid: 999_999, host: ArchiveLock.localHostName(), startedAt: "2026-12-01T00:00:00Z")
        _ = try ArchiveLock.acquire(at: directory.url, now: ISO8601DateFormatter().date(from: "2026-12-01T01:00:00Z")!)
    }

    @Test("the lock file names this computer, read without a network lookup")
    func recordsTheLocalHostName() throws {
        let directory = try TemporaryDirectory()
        let lock = try ArchiveLock.acquire(at: directory.url)
        defer { lock.release() }
        let data = try Data(contentsOf: directory.url.appendingPathComponent(ArchiveLock.fileName))
        let owner = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let name = ArchiveLock.localHostName()
        #expect(owner["host"] as? String == name)
        #expect(!name.isEmpty && name != "unknown")
        #expect(name == ArchiveLock.localHostName(), "the same every time, so a dead process's lock is recognised")
    }

        @Test("another Mac's lock is respected until it's 12 hours old")
    func otherHost() throws {
        let directory = try TemporaryDirectory()
        try writeLock(directory, pid: 1, host: "other-mac.local", startedAt: "2026-12-01T00:00:00Z")
        let formatter = ISO8601DateFormatter()
        #expect(throws: ArchiveLockError.held(host: "other-mac.local", pid: 1, since: formatter.date(from: "2026-12-01T00:00:00Z")!)) {
            try ArchiveLock.acquire(at: directory.url, now: formatter.date(from: "2026-12-01T06:00:00Z")!)
        }
        _ = try ArchiveLock.acquire(at: directory.url, now: formatter.date(from: "2026-12-01T13:00:00Z")!)
    }

    @Test("a renewed lock is respected past 12 hours, so a long first backup keeps it")
    func renewed() throws {
        let directory = try TemporaryDirectory()
        let start = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!
        let lock = try ArchiveLock.acquire(at: directory.url, now: start)
        defer { lock.release() }
        lock.renew(now: start.addingTimeInterval(11 * 3600))
        #expect(throws: ArchiveLockError.held(host: ArchiveLock.localHostName(), pid: getpid(), since: start)) {
            try ArchiveLock.acquire(at: directory.url, now: start.addingTimeInterval(20 * 3600))
        }
    }

    @Test("renewing never overwrites a lock that another run now holds")
    func renewAfterTakeover() throws {
        let directory = try TemporaryDirectory()
        let lock = try ArchiveLock.acquire(at: directory.url)
        try writeLock(directory, pid: 1, host: "other-mac.local", startedAt: "2026-12-01T00:00:00Z")
        let before = try Data(contentsOf: lock.url)
        lock.renew()
        #expect(try Data(contentsOf: lock.url) == before)
    }

    @Test("an unreadable lock file (crash while writing it) is replaced")
    func garbage() throws {
        let directory = try TemporaryDirectory()
        try Data("{not json".utf8).write(to: directory.url.appendingPathComponent(ArchiveLock.fileName))
        _ = try ArchiveLock.acquire(at: directory.url)
    }

    @Test("the held-lock message explains what to do")
    func message() {
        #expect(ArchiveLockError.held(host: "mac", pid: 1, since: Date()).description.contains("Wait for it to finish"))
    }
}
