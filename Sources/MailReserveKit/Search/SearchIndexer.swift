// SearchIndexer.swift — reads emails that can't be searched yet and adds them to search.sqlite,
// newest first. The first pass over an old archive, new mail after a backup, and carrying on after
// being interrupted are all the same thing: index whatever is missing.
//
// Reading is the slow part (an archive on a NAS gives tens of files a second), so several files are
// read at once, on threads of their own: blocking file reads would otherwise hold up Swift's shared
// threads, and with them the rest of the app.
//
// It never writes to the archive. It stops when a backup starts, so the two don't compete for the disk.

import Foundation

public struct SearchIndexer: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Everything that can be indexed is.
        case finished
        /// A backup is running; try again when it's done.
        case backupRunning
        /// The backup folder went away (a NAS share dropped, say).
        case archiveUnavailable
        case stopped
    }

    public let archive: SearchArchive
    var readers = 8
    /// Emails per transaction. At NAS speed that's a few seconds' work, so stopping is quick and
    /// little is lost.
    var batchSize = 250
    /// The most email data held in memory at once. A single bigger email is still read, alone.
    var bytesInFlight: Int64 = 64_000_000
    /// The most text indexed per email. Far beyond real messages.
    static let bodyLimit = 1_000_000

    public init(archive: SearchArchive) {
        self.archive = archive
    }

    /// Emails still to be indexed, newest first.
    public func pending() throws -> [Int64] {
        let finished = try archive.store.finishedIDs()
        return try archive.index.messageIDsNewestFirst().filter { !finished.contains($0) }
    }

    /// Indexes what's missing. Cancelling the task stops it after the files being read right now;
    /// everything read until then is kept.
    public func run(progress: @escaping @Sendable (SearchProgress) -> Void = { _ in }) async throws -> Outcome {
        var tried: Set<Int64> = []
        progress(try archive.progress())
        // Again after each pass, for mail a backup added meanwhile.
        while true {
            let ids = try pending().filter { !tried.contains($0) }
            if ids.isEmpty { return .finished }
            for start in stride(from: 0, to: ids.count, by: batchSize) {
                if Task.isCancelled { return .stopped }
                if ArchiveLock.isHeld(at: archive.root) { return .backupRunning }
                let batch = Array(ids[start..<min(start + batchSize, ids.count)])
                tried.formUnion(batch)
                let result = await read(try archive.index.messages(ids: batch))
                // A dropped share makes every read fail. That says nothing about the emails.
                let archiveIsThere = result.failures.isEmpty || isArchiveReadable()
                try archive.store.add(result.documents, failures: archiveIsThere ? result.failures : [:])
                progress(try archive.progress())
                if !archiveIsThere { return .archiveUnavailable }
            }
        }
    }

    private func isArchiveReadable() -> Bool {
        (try? Data(contentsOf: archive.root.appendingPathComponent(ArchiveMarker.fileName))) != nil
    }

    // MARK: Reading files

    private func read(_ messages: [MessageRecord]) async -> BatchResult {
        let result = BatchResult()
        let gate = ByteGate(limit: bytesInFlight)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = readers
        queue.qualityOfService = .utility
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                for message in messages {
                    queue.addOperation {
                        gate.enter(message.size)
                        defer { gate.leave(message.size) }
                        Self.read(message, root: archive.root, into: result)
                    }
                }
                queue.addBarrierBlock { continuation.resume() }
            }
        } onCancel: {
            result.stop()
        }
        return result
    }

    private static func read(_ message: MessageRecord, root: URL, into result: BatchResult) {
        guard let id = message.id, !result.isStopped else { return }
        do {
            // Without this, macOS keeps each file's temporary memory until the whole batch is done.
            try withPool {
                let data = try Data(contentsOf: root.appendingPathComponent(message.path))
                result.add(document(id: id, message: message, data: data))
            }
        } catch {
            result.fail(id, (error as NSError).localizedDescription)
        }
    }

    private static func withPool(_ body: () throws -> Void) throws {
        #if canImport(Darwin)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    static func document(id: Int64, message: MessageRecord, data: Data) -> SearchDocument {
        let mail = MIMEMessage(data)
        var document = SearchDocument(messageID: id)
        document.subject = mail.subject ?? message.subject ?? ""
        document.sender = mail.from ?? message.sender ?? ""
        document.recipients = mail.recipients
        document.body = String(mail.searchableText.prefix(bodyLimit))
        // A nameless attachment still counts as one.
        document.attachmentNames = mail.attachments.map { $0.fileName ?? $0.contentType }
        return document
    }
}

/// What the reader threads of one batch have produced.
private final class BatchResult: @unchecked Sendable {
    // @unchecked: everything is only touched while holding `lock`.
    private let lock = NSLock()
    private var found: [SearchDocument] = []
    private var failed: [Int64: String] = [:]
    private var stopped = false

    var documents: [SearchDocument] { lock.withLock { found } }
    var failures: [Int64: String] { lock.withLock { failed } }
    var isStopped: Bool { lock.withLock { stopped } }

    func add(_ document: SearchDocument) { lock.withLock { found.append(document) } }
    func fail(_ id: Int64, _ message: String) { lock.withLock { failed[id] = message } }
    func stop() { lock.withLock { stopped = true } }
}

/// Makes readers wait while too much email data is in memory.
private final class ByteGate: @unchecked Sendable {
    // @unchecked: `used` is only touched while holding `condition`.
    private let condition = NSCondition()
    private let limit: Int64
    private var used: Int64 = 0

    init(limit: Int64) { self.limit = limit }

    func enter(_ bytes: Int64) {
        condition.lock()
        while used > 0, used + bytes > limit { condition.wait() }
        used += bytes
        condition.unlock()
    }

    func leave(_ bytes: Int64) {
        condition.lock()
        used -= bytes
        condition.broadcast()
        condition.unlock()
    }
}
