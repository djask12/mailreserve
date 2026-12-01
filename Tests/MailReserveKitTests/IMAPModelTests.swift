// IMAPModelTests.swift — the pieces of the IMAP client that don't need a server: folder roles,
// error classification, dates, batching.

import Foundation
import NIOIMAP
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("IMAP models")
struct IMAPModelTests {
    @Test("folder roles come from SPECIAL-USE attributes, any case")
    func roles() {
        #expect(IMAPFolder(name: "[Gmail]/All Mail", attributes: ["\\HasNoChildren", "\\All"]).role == .all)
        #expect(IMAPFolder(name: "Bulk", attributes: ["\\junk"]).role == .junk)
        #expect(IMAPFolder(name: "INBOX", attributes: ["\\HasNoChildren"]).role == nil)
        #expect(FolderRole(attribute: "\\TRASH") == .trash)
        #expect(FolderRole(attribute: "\\Marked") == nil)
    }

    @Test("container-only folders are not selectable")
    func selectable() {
        #expect(!IMAPFolder(name: "[Gmail]", attributes: ["\\HasChildren", "\\Noselect"]).isSelectable)
        #expect(!IMAPFolder(name: "x", attributes: ["\\NonExistent"]).isSelectable)
        #expect(IMAPFolder(name: "INBOX").isSelectable)
    }

    @Test("a folder's path components default to its name, and its encoded name to UTF-8")
    func folderDefaults() {
        let folder = IMAPFolder(name: "Archive")
        #expect(folder.pathComponents == ["Archive"])
        #expect(folder.encodedName == Array("Archive".utf8))
    }

    @Test("NO replies: throttling, bad logins, and plain failures are told apart")
    func rejections() {
        #expect(IMAPError.fromRejection(command: "EXAMINE", text: "EXAMINE Server error - Please try again later", code: nil)
            == .throttled("EXAMINE Server error - Please try again later"))
        #expect(IMAPError.fromRejection(command: "LIST", text: "busy", code: "UNAVAILABLE") == .throttled("busy"))
        #expect(IMAPError.fromRejection(command: "LOGIN", text: "Invalid credentials (Failure)", code: "AUTHENTICATIONFAILED")
            == .authenticationFailed("Invalid credentials (Failure)"))
        #expect(IMAPError.fromRejection(command: "EXAMINE", text: "No such folder", code: nil)
            == .commandFailed(command: "EXAMINE", response: "No such folder"))
    }

    @Test("error messages are readable", arguments: [
        IMAPError.authenticationFailed("x"), .throttled("x"), .commandFailed(command: "LIST", response: "x"),
        .connectionClosed(nil), .connectionClosed("bye"), .unexpectedGreeting("x"),
    ])
    func descriptions(_ error: IMAPError) {
        #expect(!error.description.isEmpty)
    }

    @Test("identity before download: Gmail ID first, then Message-ID, else unknown")
    func headerIdentity() {
        let date = Date(timeIntervalSince1970: 0)
        #expect(MessageMetadata(uid: 1, internalDate: date, size: 1, gmailMessageID: 42, messageIDHeader: "<a@b>").headerIdentity == .gmail(42))
        #expect(MessageMetadata(uid: 1, internalDate: date, size: 1, messageIDHeader: "<a@b>").headerIdentity == .messageID("a@b"))
        #expect(MessageMetadata(uid: 1, internalDate: date, size: 1).headerIdentity == nil)
    }

    @Test("INTERNALDATE with a time zone becomes the right moment")
    func internalDate() throws {
        // 02-Jan-2025 14:03:09 -0800 == 2025-01-02 22:03:09 UTC
        let components = try #require(ServerMessageDate.Components(year: 2025, month: 1, day: 2, hour: 14, minute: 3, second: 9, timeZoneMinutes: -480))
        let date = try #require(Date(serverDate: ServerMessageDate(components)))
        #expect(date.timeIntervalSince1970 == 1_735_855_389)
    }

    @Test("UIDs are de-duplicated, sorted and split into batches")
    func batching() {
        #expect(NIOIMAPSession.batches([5, 1, 3, 3, 2, 4], size: 2) == [[1, 2], [3, 4], [5]])
        #expect(NIOIMAPSession.batches([], size: 10).isEmpty)
        #expect(NIOIMAPSession.uidSet([]) == nil)
        #expect(NIOIMAPSession.uidSet([1, 2, 3, 9]) != nil)
    }

    @Test("MESSAGELIMIT and Gmail detection from capabilities")
    func capabilities() {
        let yahoo = StubSession(capabilities: ["IMAP4REV1", "MESSAGELIMIT=1000"])
        #expect(yahoo.messageLimit == 1000)
        #expect(!yahoo.isGmail)
        let gmail = StubSession(capabilities: ["IMAP4REV1", "X-GM-EXT-1"])
        #expect(gmail.messageLimit == nil)
        #expect(gmail.isGmail)
    }
}

/// Only `capabilities` matters for the extension tests; the rest is never called.
private final class StubSession: IMAPSession {
    let capabilities: Set<String>
    init(capabilities: Set<String>) { self.capabilities = capabilities }
    func listFolders() async throws -> [IMAPFolder] { [] }
    func examine(_ folder: IMAPFolder) async throws -> FolderStatus { FolderStatus(exists: 0, uidValidity: nil) }
    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] { [] }
    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] { [] }
    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {}
}
