// StagingReceiver.swift — receives message bodies from the IMAP session and stores them.
//
// A message's UID can arrive after its body, so each body is first written to a staging file
// ("<account>/.staging/<n>.eml.partial", same volume as the archive) while its SHA-256 is computed.
// When the message is complete, its metadata gives the identity and final path; the staging file is
// then moved into place (an atomic rename) and only after that recorded in the index.

import Crypto
import Foundation

final class StagingReceiver: MessageBodyReceiver {
    private let context: FolderContext
    private let metadata: [UInt32: MessageMetadata]
    private let writer = ArchiveWriter()

    private var pending: PendingArchiveFile?
    private var announcedSize = 0
    private var hasher = SHA256()
    private var counter = 0

    private(set) var finished: Set<UInt32> = []
    private(set) var failed: [UInt32] = []
    private(set) var added = 0
    private(set) var linked = 0
    private(set) var bytesAdded = 0
    private(set) var errors: [String] = []

    init(context: FolderContext, metadata: [UInt32: MessageMetadata]) {
        self.context = context
        self.metadata = metadata
    }

    deinit {
        pending?.discard()
    }

    func beginBody(byteCount: Int) throws {
        pending?.discard()
        counter += 1
        let staging = context.stagingDirectory.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(counter).eml.partial")
        pending = try writer.begin(partialURL: staging)
        announcedSize = byteCount
        hasher = SHA256()
    }

    func appendBody(_ bytes: Data) throws {
        try pending?.append(bytes)
        hasher.update(data: bytes)
    }

    func finishMessage(uid: UInt32?) throws {
        let file = pending
        pending = nil
        guard let uid else {
            file?.discard()
            errors.append("The server sent a message without its UID; it will be retried.")
            return
        }
        finished.insert(uid)
        guard let file, let meta = metadata[uid] else {
            file?.discard()
            fail(uid, "The server sent no content for message UID \(uid).")
            return
        }

        let identity = meta.headerIdentity ?? .contentHash(hasher.finalize().hexString)
        if let id = try context.archivedMessage(identity, metadata: meta, size: file.bytesWritten) {
            // Already archived (same content seen elsewhere): keep the old copy, just link it.
            file.discard()
            try context.link(id, uid: uid, labels: meta.gmailLabels)
            linked += 1
            return
        }

        let destination = context.layout.messageURL(
            email: context.email, folderPath: context.archivePath, internalDate: meta.internalDate,
            subject: meta.subject, identity: identity
        )
        let result: ArchiveWriteResult
        do {
            // Check against the literal size the server announced: proves nothing was truncated.
            result = try file.commit(to: destination, expectedSize: announcedSize)
        } catch let error as ArchiveWriterError {
            fail(uid, error.description)
            return
        }
        let record = MessageRecord(
            accountID: context.accountID, identity: identity, path: context.layout.relativePath(of: result.url),
            internalDate: meta.internalDate, size: Int64(file.bytesWritten), subject: meta.subject, sender: meta.from,
            addedAt: context.now()
        )
        try context.index.addMessage(record, folderID: context.folderID, uid: Int64(uid), labels: meta.gmailLabels)
        added += 1
        bytesAdded += file.bytesWritten
    }

    /// Requested messages the server never returned count as failures (retried next run).
    func markUnreturned(_ requested: [UInt32]) {
        for uid in requested where !finished.contains(uid) {
            fail(uid, "The server didn't return message UID \(uid).")
        }
    }

    private func fail(_ uid: UInt32, _ message: String) {
        failed.append(uid)
        errors.append(message)
    }
}

/// Everything the engine knows about the folder being synced.
struct FolderContext {
    let index: IndexStore
    let layout: ArchiveLayout
    let accountID: String
    let email: String
    let folderID: Int64
    let archivePath: [String]
    let stagingDirectory: URL
    let isGmail: Bool
    let now: @Sendable () -> Date

    /// The message in the archive that this one is a copy of, if any.
    func archivedMessage(_ identity: MessageIdentity, metadata: MessageMetadata, size: Int) throws -> Int64? {
        try index.archivedMessage(accountID: accountID, identity: identity, internalDate: metadata.internalDate, size: size)
    }

    func link(_ messageID: Int64, uid: UInt32, labels: [String]) throws {
        try index.linkMessage(messageID, folderID: folderID, uid: Int64(uid))
        if isGmail { try index.setLabels(labels, messageID: messageID) }
    }
}
