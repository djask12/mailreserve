// IMAPSession.swift — the interface the sync engine uses to talk to a mail server. NIOIMAPService
// is the real implementation; tests substitute a fake.
//
// Rule from the M0 Yahoo run: no command may produce one unbounded response line (swift-nio-imap
// rejects lines over 8 KB). So there is deliberately no "UID SEARCH ALL": UIDs are listed in
// batches by sequence range instead.

import Foundation

/// A logged-in connection. One command runs at a time; use it from a single task.
public protocol IMAPSession: AnyObject {
    /// Capabilities advertised after login, uppercased (e.g. "X-GM-EXT-1", "MESSAGELIMIT=1000").
    var capabilities: Set<String> { get }

    /// Every folder (LIST "" "*").
    func listFolders() async throws -> [IMAPFolder]

    /// Opens `folder` read-only (EXAMINE), so nothing on the server changes. On servers with
    /// CONDSTORE it also asks for HIGHESTMODSEQ.
    func examine(_ folder: IMAPFolder) async throws -> FolderStatus

    /// UIDs of the messages at sequence numbers `range` (1-based) in the examined folder, ascending.
    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32]

    /// Metadata for the given UIDs in the examined folder. Missing UIDs are simply absent.
    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata]

    /// Gmail labels of the messages with UIDs in `range` in the examined folder. With `changedSince`,
    /// only messages changed after that HIGHESTMODSEQ (CONDSTORE's CHANGEDSINCE), usually a handful.
    func labels(inUIDRange range: ClosedRange<UInt32>, changedSince: UInt64?) async throws -> [LabelUpdate]

    /// Streams the raw bytes of each message (BODY.PEEK[], so read flags never change).
    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws
}

/// Receives message bodies as they stream in, one message at a time:
/// beginBody, appendBody..., finishMessage. A message's UID may arrive before or after its body,
/// so it is reported at the end. finishMessage can also come without beginBody (no body sent).
public protocol MessageBodyReceiver: AnyObject {
    func beginBody(byteCount: Int) throws
    func appendBody(_ bytes: Data) throws
    func finishMessage(uid: UInt32?) throws
}

/// Opens sessions. `withSession` connects, logs in, runs `body`, then logs out and closes, even
/// when `body` throws.
public protocol IMAPService: Sendable {
    @discardableResult
    func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T
}

extension IMAPSession {
    /// The server's per-command message limit (Yahoo advertises MESSAGELIMIT=1000), if any.
    public var messageLimit: Int? {
        capabilities.lazy.compactMap { capability -> Int? in
            guard capability.hasPrefix("MESSAGELIMIT=") else { return nil }
            return Int(capability.dropFirst("MESSAGELIMIT=".count))
        }.first
    }

    public var isGmail: Bool { capabilities.contains("X-GM-EXT-1") }
}
