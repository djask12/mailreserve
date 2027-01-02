// SyncEngine.swift — backs up one account over an open IMAP session.
//
// For each selected folder:
//   1. EXAMINE (read-only). If UIDVALIDITY changed, the server renumbered the folder: forget its old
//      UIDs and rescan. Messages already archived are recognised by identity, so nothing is re-saved.
//   2. List every UID on the server, in sequence-range batches (never one-line UID SEARCH ALL).
//   3. Take the UIDs above the folder's committed high-water mark, in batches: fetch metadata; link
//      messages already archived; download the rest through StagingReceiver.
//   4. Advance the high-water mark only past messages that are safely stored, so anything that
//      failed is retried next run.
//   5. Gmail only (CONDSTORE): refresh the labels of mail archived by earlier runs, asking only for
//      messages changed since the HIGHESTMODSEQ stored last time. Labels of new mail are saved with it.
//   6. UIDs that vanished from the server lose their link. Once every folder is done, a message left
//      in no folder that's still on the server is flagged "deleted on server" (its file is never touched). Deciding at the end
//      means mail moved between folders (gone from INBOX, new in "2023 Mail") is never flagged.
//
// A folder that's gone from the server (deleted or renamed) is marked, and keeps its messages in the
// index, so the app can still show it.
//
// Stopping: the engine checks for task cancellation before each folder and each batch, and throws
// CancellationError. Everything committed so far stays (each batch is complete on disk and in the
// index before the next starts), so the next run simply continues.

import Foundation

public struct SyncEngine: Sendable {
    public let index: IndexStore
    public let layout: ArchiveLayout
    /// Yahoo's regular server shows at most this many messages per folder, so exactly this many is suspect.
    static let yahooFolderCap = 10_000
    /// Messages per metadata/body round trip.
    public var batchSize: Int
    /// Messages per command in a full Gmail label refresh (labels only, so bigger batches are fine).
    public var labelBatchSize = 500
    /// Live updates: each folder as it starts, and each batch of new mail.
    public var progress: @Sendable (BackupProgress) -> Void = { _ in }
    let now: @Sendable () -> Date

    public init(index: IndexStore, layout: ArchiveLayout, batchSize: Int = 100, now: @escaping @Sendable () -> Date = { Date() }) {
        self.index = index
        self.layout = layout
        self.batchSize = batchSize
        self.now = now
    }

    /// Deletes half-downloaded files left by a crashed run. Call it before connecting, not during a
    /// session: slow disk work while logged in leaves the connection silent, and the idle timeout then
    /// closes it. Only the staging folder is searched, because downloads are never written anywhere
    /// else and walking a big archive on a NAS takes minutes.
    public func removeLeftovers(account: AccountConfig) {
        ArchiveWriter().removeStalePartials(under: layout.stagingDirectory(email: account.email))
    }

    /// Syncs every selected folder. Throttling and lost connections stop the account (the next run
    /// resumes); a folder that the server refuses is recorded and skipped.
    public func sync(account: AccountConfig, session: any IMAPSession) async throws -> AccountSyncReport {
        try index.ensureAccount(account.id, provider: account.provider)
        var report = AccountSyncReport(email: account.email)
        let onServer = try await session.listFolders()
        let selection = try FolderSelection.select(from: onServer, for: account)
        // Every mailbox has an inbox, so an empty list is a server hiccup, not a mass deletion.
        let existing = onServer.filter(\.isSelectable).map(\.name)
        if !existing.isEmpty {
            try nameRebuiltFolders(account: account, selection: selection, onServer: onServer)
            report.missingFolders = try index.updateMissingFolders(accountID: account.id, onServer: existing, now: now())
        }
        // Folders that aren't backed up aren't looked at, so mail last seen there isn't known to be deleted.
        var uncertain = Array(Set(existing).subtracting(selection.map(\.folder.name)))
        try index.clearServerCounts(accountID: account.id, except: selection.map(\.folder.name))
        for (offset, selected) in selection.enumerated() {
            try Task.checkCancellation()
            do {
                let result = try await syncFolder(selected, account: account, session: session, position: offset + 1, of: selection.count)
                report.folders.append(result)
                // Yahoo may be hiding mail, or the whole folder had to be matched again and not everything
                // was found yet: what's missing isn't known to be deleted.
                let hidesMail = account.provider == .yahoo && result.exists == Self.yahooFolderCap
                if hidesMail || (result.scannedFromStart && result.failed > 0) { uncertain.append(result.name) }
            } catch IMAPError.commandFailed(let command, let response) {
                // Not checked this time, so don't keep showing the count from an earlier run.
                if var state = try index.folder(accountID: account.id, name: selected.folder.name) {
                    state.serverCount = nil
                    state.serverCheckedAt = nil
                    try index.saveFolder(state)
                }
                var failed = FolderSyncReport(name: selected.folder.name, exists: 0)
                failed.errors.append("\(command) failed: \(response)")
                report.folders.append(failed)
                uncertain.append(selected.folder.name)
            }
        }
        report.deletedOnServer = try index.flagDeletedOnServer(accountID: account.id, uncertain: uncertain)
        return report
    }

    /// After the index was rebuilt from the files, its folders are named after the archive's. Gives them the
    /// server's names, so their mail isn't taken for mail from deleted folders.
    private func nameRebuiltFolders(account: AccountConfig, selection: [SelectedFolder], onServer: [IMAPFolder]) throws {
        func key(_ path: [String]) -> String { path.map(FileNameSanitizer.pathComponent).joined(separator: "/").lowercased() }
        // Folders that are backed up come first, should two have the same cleaned-up name.
        let names = selection.map { (key($0.archivePath), $0.folder.name) }
            + onServer.filter(\.isSelectable).map { (key($0.pathComponents), $0.name) }
        try index.nameRebuiltFolders(accountID: account.id, names: Dictionary(names, uniquingKeysWith: { first, _ in first }))
    }

    func syncFolder(_ selected: SelectedFolder, account: AccountConfig, session: any IMAPSession, position: Int = 1, of count: Int = 1) async throws -> FolderSyncReport {
        let folder = selected.folder
        let status = try await session.examine(folder)
        var report = FolderSyncReport(name: folder.name, exists: status.exists)
        progress(.folder(account: account.email, name: folder.name, position: position, count: count, onServer: status.exists))

        // Folder state and UIDVALIDITY.
        var state = try index.folder(accountID: account.id, name: folder.name)
            ?? FolderState(accountID: account.id, name: folder.name)
        state.role = folder.role?.rawValue
        let currentValidity = status.uidValidity.map(Int64.init)
        if let known = state.uidValidity, let currentValidity, known != currentValidity, let id = state.id {
            try index.resetFolder(id, uidValidity: currentValidity)
            state.highestUID = 0
            state.highestModSeq = nil
            report.uidValidityReset = true
            report.warnings.append("The server renumbered this folder; it was rescanned without re-downloading.")
        }
        state.uidValidity = currentValidity ?? state.uidValidity
        report.scannedFromStart = state.highestUID == 0
        // Saved before downloading, so an interrupted run shows how much is still missing.
        state.serverCount = status.exists
        state.serverCheckedAt = now()
        state = try index.saveFolder(state)
        guard let folderID = state.id else { preconditionFailure("saved folder has no id") }
        // Messages up to here were archived by earlier runs; only their labels can be out of date.
        let archivedBefore = state.highestUID

        // Provider limits worth telling the user about.
        let capped = account.provider == .yahoo && status.exists == Self.yahooFolderCap
        if capped {
            report.warnings.append("Shows exactly 10,000 messages: Yahoo may be hiding older mail here. Messages missing from this listing are not marked deleted.")
        } else if account.provider == .yahoo && status.exists >= 100_000 {
            report.warnings.append("Over 100,000 messages: Yahoo says folders this big may not download fully. Split it into smaller folders in Yahoo Mail.")
        }

        let serverUIDs = status.exists > 0 ? try await session.uids(inSequenceRange: 1...status.exists) : []
        let context = FolderContext(
            index: index, layout: layout, accountID: account.id, email: account.email, folderID: folderID,
            archivePath: selected.archivePath,
            stagingDirectory: layout.stagingDirectory(email: account.email),
            isGmail: session.isGmail, now: now
        )

        // New messages, in batches. Once anything fails, the high-water mark stops just below it.
        var blocked = false
        let candidates = serverUIDs.filter { Int64($0) > state.highestUID }
        for start in stride(from: 0, to: candidates.count, by: batchSize) {
            try Task.checkCancellation()
            let end = min(start + batchSize, candidates.count)
            let batch = Array(candidates[start..<end])
            let firstFailure = try await syncBatch(batch, context: context, session: session, report: &report)
            progress(.downloaded(account: account.email, folder: folder.name, done: end, total: candidates.count))
            if !blocked {
                let mark = firstFailure.map { Int64($0) - 1 } ?? Int64(batch.last ?? 0)
                if mark > state.highestUID {
                    state.highestUID = mark
                    state.lastSyncedAt = now()
                    state = try index.saveFolder(state)
                }
                blocked = firstFailure != nil
            }
        }
        if candidates.isEmpty {
            state.lastSyncedAt = now()
            state = try index.saveFolder(state)
        }

        if session.isGmail, let current = status.highestModSeq {
            try await refreshLabels(state: &state, archivedUpTo: archivedBefore, currentModSeq: current, session: session, report: &report)
        }

        // Vanished UIDs (skipped when the listing may be truncated by Yahoo's cap).
        if !capped {
            let onServer = Set(serverUIDs.map(Int64.init))
            let gone = try index.uids(folderID: folderID).filter { !onServer.contains($0) }
            try index.unlinkUIDs(gone, folderID: folderID)
            report.removed = gone.count
        }
        return report
    }

    /// Gmail labels change all the time (archiving, starring, filing). CONDSTORE gives each change a
    /// higher mod-sequence, so after the first refresh only messages changed since the stored
    /// HIGHESTMODSEQ come back, usually a handful. A refused command is a warning, not a failure: the
    /// stored value doesn't move, so the next run asks again.
    private func refreshLabels(state: inout FolderState, archivedUpTo highestUID: Int64, currentModSeq: UInt64,
                               session: any IMAPSession, report: inout FolderSyncReport) async throws {
        guard let folderID = state.id else { return }
        let stored = state.highestModSeq.map(UInt64.init)
        if highestUID > 0 && stored != currentModSeq {
            do {
                if let stored {
                    let updates = try await session.labels(inUIDRange: 1...UInt32(highestUID), changedSince: stored)
                    report.labelsUpdated += try index.updateLabels(updates, folderID: folderID)
                } else {
                    // No refresh yet (archived before labels were tracked): fetch every archived
                    // message's labels once, in UID ranges of known messages so no reply is huge.
                    let known = try index.uids(folderID: folderID).filter { $0 <= highestUID }
                    for start in stride(from: 0, to: known.count, by: labelBatchSize) {
                        try Task.checkCancellation()
                        let chunk = known[start..<min(start + labelBatchSize, known.count)]
                        guard let low = chunk.first, let high = chunk.last else { continue }
                        let updates = try await session.labels(inUIDRange: UInt32(low)...UInt32(high), changedSince: nil)
                        report.labelsUpdated += try index.updateLabels(updates, folderID: folderID)
                    }
                }
            } catch IMAPError.commandFailed(let command, let response) {
                report.warnings.append("Couldn't refresh Gmail labels (\(command) failed: \(response)). They'll be refreshed next run.")
                return
            }
        }
        state.highestModSeq = Int64(currentModSeq)
        state = try index.saveFolder(state)
    }

    /// Handles one batch of new UIDs; returns the lowest UID that failed, if any.
    private func syncBatch(_ batch: [UInt32], context: FolderContext, session: any IMAPSession, report: inout FolderSyncReport) async throws -> UInt32? {
        let metadata = try await session.metadata(forUIDs: batch)
        var byUID: [UInt32: MessageMetadata] = [:]
        var toDownload: [UInt32] = []
        // Identities being downloaded in this batch -> further UIDs with the same identity.
        var waiting: [MessageIdentity: [UInt32]] = [:]

        for meta in metadata {
            byUID[meta.uid] = meta
            if let identity = meta.headerIdentity {
                if let id = try context.archivedMessage(identity, metadata: meta, size: meta.size) {
                    try context.link(id, uid: meta.uid, labels: meta.gmailLabels)
                    report.linked += 1
                    continue
                }
                if waiting[identity] != nil {
                    waiting[identity]?.append(meta.uid)
                    continue
                }
                waiting[identity] = []
            }
            toDownload.append(meta.uid)
        }

        var failed: [UInt32] = []
        if !toDownload.isEmpty {
            let receiver = StagingReceiver(context: context, metadata: byUID)
            try await session.fetchBodies(uids: toDownload, into: receiver)
            receiver.markUnreturned(toDownload)
            report.added += receiver.added
            report.linked += receiver.linked
            report.bytesAdded += receiver.bytesAdded
            report.errors += receiver.errors
            failed += receiver.failed
        }

        // Duplicates within the batch link to the copy that was just stored.
        for (identity, uids) in waiting where !uids.isEmpty {
            if let existing = try index.message(accountID: context.accountID, identity: identity), let id = existing.id {
                for uid in uids {
                    try context.link(id, uid: uid, labels: byUID[uid]?.gmailLabels ?? [])
                    report.linked += 1
                }
            } else {
                failed += uids
            }
        }

        report.failed += failed.count
        return failed.min()
    }
}
