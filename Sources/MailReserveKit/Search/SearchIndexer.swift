// SearchIndexer.swift — reads emails that can't be searched yet and adds them to search.sqlite,
// newest first. The first pass over an old archive, new mail after a backup, and carrying on after
// being interrupted are all the same thing: index whatever is missing.
//
// Reading is the slow part, so several files are read at once (see ParallelFileReader).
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

    private func read(_ messages: [MessageRecord]) async -> (documents: [SearchDocument], failures: [Int64: String]) {
        let root = archive.root
        let result = await ParallelFileReader(readers: readers, bytesInFlight: bytesInFlight).read(
            messages, url: { root.appendingPathComponent($0.path) }, size: { $0.size },
            transform: { message, data in message.id.map { Self.document(id: $0, message: message, data: data) } }
        )
        var failures: [Int64: String] = [:]
        for (message, reason) in result.failures { if let id = message.id { failures[id] = reason } }
        return (result.outputs.compactMap { $0 }, failures)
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
