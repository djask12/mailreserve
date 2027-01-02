// ArchiveLock.swift — stops two backups writing to the same archive at once (two Terminal windows,
// or two Macs sharing a NAS archive). A lock file ".mailreserve.lock" at the archive root records
// who holds it. It's created atomically (O_CREAT | O_EXCL), so only one run can win.
//
// A lock is stale, and is taken over, when its process on this Mac is gone (it crashed or was
// killed), or when it wasn't taken or renewed within `staleAfter` (a run on another Mac that never
// cleaned up). A first backup of a big mailbox can run longer than that, so runs call `renew`.

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public enum ArchiveLockError: Error, Equatable, CustomStringConvertible {
    case held(host: String, pid: Int32, since: Date)

    public var description: String {
        switch self {
        case .held(let host, let pid, let since):
            return "Another backup is already running on this archive (\(host), process \(pid), since \(since)). Wait for it to finish."
        }
    }
}

public final class ArchiveLock {
    public static let fileName = ".mailreserve.lock"

    struct Owner: Codable {
        var pid: Int32
        var host: String
        var startedAt: Date
        /// When the running backup last said it's still going (absent until the first `renew`).
        var renewedAt: Date?
    }

    public let url: URL
    private let owner: Owner
    private var held = true

    private init(url: URL, owner: Owner) {
        self.url = url
        self.owner = owner
    }

    deinit {
        release()
    }

    /// Takes the lock for `root`, or throws `ArchiveLockError.held` if a live run has it.
    public static func acquire(at root: URL, now: Date = Date(), staleAfter: TimeInterval = 12 * 3600) throws -> ArchiveLock {
        let url = root.appendingPathComponent(fileName)
        let me = Owner(pid: getpid(), host: localHostName(), startedAt: now)
        for _ in 0..<2 {
            if try create(url, owner: me) { return ArchiveLock(url: url, owner: me) }
            // Someone has it. Take it over only if it's stale.
            guard let owner = read(url) else {
                // Unreadable (half-written by a crash): treat as stale.
                try? FileManager.default.removeItem(at: url)
                continue
            }
            guard isStale(owner, now: now, staleAfter: staleAfter) else {
                throw ArchiveLockError.held(host: owner.host, pid: owner.pid, since: owner.startedAt)
            }
            try? FileManager.default.removeItem(at: url)
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
    }

    /// Whether a live backup, here or on another Mac, has the archive right now. Only looks.
    public static func isHeld(at root: URL, now: Date = Date(), staleAfter: TimeInterval = 12 * 3600) -> Bool {
        guard let owner = read(root.appendingPathComponent(fileName)) else { return false }
        return !isStale(owner, now: now, staleAfter: staleAfter)
    }

    private static func isStale(_ owner: Owner, now: Date, staleAfter: TimeInterval) -> Bool {
        let deadHere = owner.host == localHostName() && !isAlive(owner.pid)
        let tooOld = now.timeIntervalSince(owner.renewedAt ?? owner.startedAt) > staleAfter
        return deadHere || tooOld
    }

    /// This computer's name as the system knows it ("Daytons-MacBook-Pro.local"), from gethostname(),
    /// which only reads a kernel setting. Not ProcessInfo.hostName: that can look the name up on the
    /// network, and on macOS 15+ that makes macOS ask "Allow MailReserve to find devices on local
    /// networks?", for an app that never needs to.
    public static func localHostName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return "unknown" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = String(decoding: bytes, as: UTF8.self)
        return name.isEmpty ? "unknown" : name
    }

    /// Records that this run is still going, so another Mac doesn't take the lock for abandoned. Does
    /// nothing if the lock file is no longer ours. A failed write is harmless: the next call retries.
    public func renew(now: Date = Date()) {
        guard held, let current = Self.read(url), current.pid == owner.pid, current.host == owner.host else { return }
        var renewed = owner
        renewed.renewedAt = now
        // Atomic, so another run never reads a half-written lock (which it would treat as stale).
        try? Self.encode(renewed).write(to: url, options: .atomic)
    }

    /// Releases the lock (also happens automatically when the lock is dropped).
    public func release() {
        guard held else { return }
        held = false
        try? FileManager.default.removeItem(at: url)
    }

    /// Creates the lock file only if it doesn't exist yet; false if it already does.
    private static func create(_ url: URL, owner: Owner) throws -> Bool {
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        if descriptor < 0 {
            if errno == EEXIST { return false }
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        defer { close(descriptor) }
        let data = try encode(owner)
        _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        return true
    }

    private static func encode(_ owner: Owner) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(owner)
    }

    private static func read(_ url: URL) -> Owner? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Owner.self, from: $0) }
    }

    /// kill(pid, 0) checks for a process without signalling it; EPERM means it exists but isn't ours.
    private static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
