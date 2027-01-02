// IndexRebuilder.swift — makes index.sqlite again from the .eml files, for a new Mac or a damaged index.
//
// The files don't hold everything the index does: Gmail IDs and labels, exact times, folders' real names
// and "deleted on the server" are missing. If the old index can still be read, they're copied from it.
// Otherwise the next backup brings them back for all mail that's still on the server. Either way, that
// backup recognises the mail that's already here instead of downloading it again (see
// IndexStore.archivedMessage), and fills in the folders' UIDs.
//
// Order of operations, so that there is a complete index at every moment:
//   1. build "index.rebuilding.sqlite" beside the real one. If that's interrupted, the next rebuild
//      carries on with it;
//   2. copy what the files don't tell from the old index, if it can still be read;
//   3. keep the old index as "index.previous.sqlite";
//   4. rename the new one to "index.sqlite", which replaces the old one in a single step.
// The archive is only read, apart from the lock that keeps backups away.

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public enum RebuildError: Error, Equatable, CustomStringConvertible {
    case noArchive
    case noEmails
    case cannotList(String)
    case archiveWentAway

    public var description: String {
        switch self {
        case .noArchive: return "The backup folder has no MailReserve backup in it."
        case .noEmails: return "No backed-up emails were found in the backup folder, so the index was left as it is."
        case .cannotList(let reason): return "Couldn't go through the backup folder (\(reason)). The index was left as it is."
        case .archiveWentAway: return "The backup folder went away. Run this again when it's back; it continues from here."
        }
    }
}

public struct RebuildReport: Equatable, Sendable {
    public enum OldIndex: Equatable, Sendable {
        /// What the files don't contain was copied from it.
        case copied
        /// There wasn't one.
        case none
        /// It couldn't be read, or not all of it.
        case unreadable
    }

    /// Emails in the new index.
    public var messages = 0
    /// Files that are second copies of an email already counted.
    public var duplicates = 0
    /// Files that couldn't be read, relative to the archive, with the reason.
    public var unreadable: [String: String] = [:]
    public var oldIndex = OldIndex.none
}

public struct IndexRebuilder: Sendable {
    public let config: AppConfig
    public let supportDirectory: URL
    var batchSize = 250
    let now: @Sendable () -> Date

    public init(config: AppConfig, supportDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.supportDirectory = supportDirectory
        self.now = now
    }

    /// Rebuilds the index. `progress` gets the number of emails done and the total. Throws
    /// `CancellationError` if the task is cancelled; what was read so far is used next time.
    public func run(progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> RebuildReport {
        guard let destination = config.destination else { throw BackupError.noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        let status = DestinationCheck.check(root)
        guard status.isReady else { throw BackupError.destinationUnavailable(status) }
        guard let marker = try ArchiveMarker.open(at: root) else { throw RebuildError.noArchive }
        let lock: ArchiveLock
        do {
            lock = try ArchiveLock.acquire(at: root, now: now())
        } catch let error as ArchiveLockError {
            throw BackupError.alreadyRunning(error.description)
        }
        defer { lock.release() }

        let files = try Self.list(root)
        guard !files.isEmpty else { throw RebuildError.noEmails }
        let indexURL = marker.indexURL(supportDirectory: supportDirectory)
        let newURL = Self.sibling(of: indexURL, "index.rebuilding.sqlite")
        let new = try Self.openUnfinished(newURL)
        defer { try? new.close() }

        // Carry on from an interrupted rebuild.
        let done = try new.paths()
        try new.removeMessages(paths: done.subtracting(files.map(\.path)))
        let missing = files.filter { !done.contains($0.path) }

        var report = RebuildReport()
        let accounts = Dictionary(config.accounts.map { (FileNameSanitizer.pathComponent($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        var handled = files.count - missing.count
        var renewedAt = now()
        progress(handled, files.count)
        for start in stride(from: 0, to: missing.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = Array(missing[start..<min(start + batchSize, missing.count)])
            let result = await ParallelFileReader().read(
                batch, url: { root.appendingPathComponent($0.path) }, size: { $0.size },
                transform: { file, data in Self.message(file, data: data, account: accounts[file.accountDirectory]) }
            )
            // A dropped share makes every read fail. That says nothing about the emails.
            if !result.failures.isEmpty, (try? ArchiveMarker.open(at: root)) != marker { throw RebuildError.archiveWentAway }
            for (file, reason) in result.failures { report.unreadable[file.path] = reason }
            // By path, so the same archive always gives the same index.
            let messages = result.outputs.sorted { $0.file.path < $1.file.path }
            report.duplicates += try new.addRebuilt(messages, now: now())
            handled += batch.count
            progress(handled, files.count)
            if now().timeIntervalSince(renewedAt) > 600 {
                lock.renew(now: now())
                renewedAt = now()
            }
        }
        // A batch that was cancelled halfway has gaps.
        try Task.checkCancellation()

        if FileManager.default.fileExists(atPath: indexURL.path) {
            do {
                let old = try IndexStore(url: indexURL)
                defer { try? old.close() }
                // Separately: damage in one place shouldn't cost the other.
                let parts = [Result { try new.copyRuns(from: old) }, Result { try new.copyDetails(from: old) }]
                for part in parts { try part.get() }
                report.oldIndex = .copied
            } catch {
                report.oldIndex = .unreadable
            }
        }
        report.messages = try new.messageCount()
        try new.close()
        try Self.replace(indexURL, with: newURL)
        return report
    }

    // MARK: Reading the archive

    /// Every email file in the archive, in order of path. Fails rather than leave part of it out.
    static func list(_ root: URL) throws -> [ArchivedFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        var problem: String?
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) { url, error in
            problem = "\(url.lastPathComponent): \((error as NSError).localizedDescription)"
            return false
        }
        guard let enumerator else { throw RebuildError.cannotList("it can't be opened") }
        let layout = ArchiveLayout(root: root)
        var files: [ArchivedFile] = []
        for case let url as URL in enumerator where url.pathExtension == "eml" {
            // Built up again from the root, as a backup does it, so accents are spelled the same way in the
            // index whatever way the disk spells them.
            let path = layout.relativePath(of: root.appendingPathComponent(layout.relativePath(of: url)))
            guard var file = ArchivedFile(relativePath: path) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            file.size = Int64(values?.fileSize ?? 0)
            file.modifiedAt = values?.contentModificationDate
            files.append(file)
        }
        if let problem { throw RebuildError.cannotList(problem) }
        return files.sorted { $0.path < $1.path }
    }

    static func message(_ file: ArchivedFile, data: Data, account: AccountConfig?) -> RebuiltMessage {
        let headers = MIMEMessage.headers(of: data)
        // The hash in the file name tells which kind of identity the message was saved under. When it's
        // neither of the two that can be worked out from the file, it was a Gmail ID.
        var identity = MessageIdentity.recovered(shortHash: file.shortHash, path: file.path)
        if let fromHeader = headers["message-id"].flatMap(MessageIdentity.init(messageIDHeader:)), fromHeader.shortHash == file.shortHash {
            identity = fromHeader
        } else if case let fromContent = MessageIdentity.contentHash(of: data), fromContent.shortHash == file.shortHash {
            identity = fromContent
        }
        return RebuiltMessage(
            file: file, accountID: account?.id ?? file.accountDirectory.lowercased(),
            provider: account?.provider ?? (file.folderPath == ArchiveLayout.gmailFolderPath ? .gmail : .imap),
            identity: identity, size: Int64(data.count),
            subject: headers["subject"].map(EncodedWords.decode), sender: headers["from"].map(EncodedWords.decode)
        )
    }

    // MARK: Index files

    private static let sideFiles = ["-journal", "-wal", "-shm"]

    private static func sibling(of indexURL: URL, _ name: String) -> URL {
        indexURL.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// The index an interrupted rebuild left behind, or a new one.
    private static func openUnfinished(_ url: URL) throws -> IndexStore {
        do {
            return try IndexStore(url: url)
        } catch {
            // Damaged: start over.
            for suffix in [""] + sideFiles { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            return try IndexStore(url: url)
        }
    }

    static func replace(_ indexURL: URL, with newURL: URL) throws {
        let files = FileManager.default
        let previous = sibling(of: indexURL, "index.previous.sqlite")
        if files.fileExists(atPath: indexURL.path) {
            for suffix in [""] + sideFiles where files.fileExists(atPath: previous.path + suffix) {
                try files.removeItem(atPath: previous.path + suffix)
            }
            // A second name for the same file, so "index.sqlite" never disappears.
            try files.linkItem(at: indexURL, to: previous)
        }
        // SQLite applies a leftover "-journal" to whatever file has the matching name, so the old index's
        // must not be there when the new one takes its place.
        for suffix in sideFiles where files.fileExists(atPath: indexURL.path + suffix) {
            try? files.removeItem(atPath: previous.path + suffix)
            try files.moveItem(atPath: indexURL.path + suffix, toPath: previous.path + suffix)
        }
        guard rename(newURL.path, indexURL.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: indexURL.path])
        }
    }
}
