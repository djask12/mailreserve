// FakeMailServer.swift — an in-memory IMAP server for unit tests (engine and CLI). Tests change the
// mailbox between runs (add, move, delete, renumber) and can inject trouble: a connection that dies
// after N bodies, throttling, a truncated body.

import Foundation
import MailReserveKit

public final class FakeMailServer: @unchecked Sendable {
    // @unchecked: tests drive it from one task at a time.
    public struct Message {
        public var uid: UInt32
        public var raw: [UInt8]
        public var internalDate: Date
        public var gmailID: UInt64?
        public var labels: [String]
        /// CONDSTORE mod-sequence: set when the message arrives and raised by every label change.
        public var modSeq: UInt64
    }

    /// One label refresh the engine asked for.
    public struct LabelRequest: Equatable, Sendable {
        public var range: ClosedRange<UInt32>
        public var changedSince: UInt64?

        public init(range: ClosedRange<UInt32>, changedSince: UInt64?) {
            self.range = range
            self.changedSince = changedSince
        }
    }

    public struct Folder {
        public var name: String
        public var attributes: [String]
        public var uidValidity: UInt32
        public var nextUID: UInt32 = 1
        public var messages: [Message] = []
        /// Pretend EXISTS (and listing) is capped, like Yahoo's regular server.
        public var visibleLimit: Int?
    }

    public var folders: [Folder] = []
    public var capabilities: Set<String> = ["IMAP4REV1"]
    /// Throw `connectionClosed` after this many more bodies (then reset).
    public var dropConnectionAfterBodies: Int?
    /// Bodies each connection serves before it drops, like Yahoo ending every session after an hour.
    public var bodiesPerConnection: Int?
    /// Called at the start of every connection.
    public var onConnect: (() -> Void)?
    public var throttleExamine = false
    /// Throttle only the next N EXAMINEs, then behave.
    public var throttleNextExamines = 0
    /// Announce more bytes than are sent for this UID (a truncated download).
    public var truncateUID: UInt32?
    public private(set) var downloadedUIDs: [UInt32] = []
    /// Every label refresh, in order.
    public private(set) var labelRequests: [LabelRequest] = []
    /// Refuse label refreshes (a NO reply).
    public var refuseLabelRefresh = false
    /// The server's latest mod-sequence (CONDSTORE), shared by all folders like Gmail's.
    public private(set) var highestModSeq: UInt64 = 1

    /// `gmail: true` advertises Gmail's extensions and CONDSTORE, as Gmail does.
    public init(gmail: Bool = false) {
        if gmail { capabilities.formUnion(["X-GM-EXT-1", "CONDSTORE"]) }
    }

    public func addFolder(_ name: String, attributes: [String] = [], uidValidity: UInt32 = 1) {
        folders.append(Folder(name: name, attributes: attributes, uidValidity: uidValidity))
    }

    @discardableResult
    public func append(_ raw: [UInt8], to folder: String, date: Date = Date(timeIntervalSince1970: 1_735_855_389),
                gmailID: UInt64? = nil, labels: [String] = []) -> UInt32 {
        let index = folderIndex(folder)
        let uid = folders[index].nextUID
        folders[index].nextUID += 1
        highestModSeq += 1
        folders[index].messages.append(Message(uid: uid, raw: raw, internalDate: date, gmailID: gmailID, labels: labels, modSeq: highestModSeq))
        return uid
    }

    /// Changes a message's Gmail labels, as relabelling in Gmail does (raising its mod-sequence).
    public func setLabels(_ labels: [String], uid: UInt32, in folder: String) {
        let index = folderIndex(folder)
        let position = folders[index].messages.firstIndex { $0.uid == uid }!
        highestModSeq += 1
        folders[index].messages[position].labels = labels
        folders[index].messages[position].modSeq = highestModSeq
    }

    /// A change that isn't a label change (say, marked read): raises the mod-sequence only.
    public func touch(uid: UInt32, in folder: String) {
        let index = folderIndex(folder)
        let position = folders[index].messages.firstIndex { $0.uid == uid }!
        highestModSeq += 1
        folders[index].messages[position].modSeq = highestModSeq
    }

    public func remove(uid: UInt32, from folder: String) {
        folders[folderIndex(folder)].messages.removeAll { $0.uid == uid }
    }

    /// Moves a message the way Yahoo does: gone from one folder, new UID in the other.
    @discardableResult
    public func move(uid: UInt32, from source: String, to destination: String) -> UInt32 {
        let message = folders[folderIndex(source)].messages.first { $0.uid == uid }!
        remove(uid: uid, from: source)
        return append(message.raw, to: destination, date: message.internalDate, gmailID: message.gmailID, labels: message.labels)
    }

    /// The server rebuilt the folder: new UIDVALIDITY and all-new UIDs for the same messages.
    public func renumber(_ folder: String) {
        let index = folderIndex(folder)
        folders[index].uidValidity += 1000
        folders[index].nextUID += 500
        for position in folders[index].messages.indices {
            folders[index].messages[position].uid = folders[index].nextUID
            folders[index].nextUID += 1
        }
    }

    public func clearDownloads() { downloadedUIDs = [] }

    fileprivate func startConnection() {
        if let bodiesPerConnection { dropConnectionAfterBodies = bodiesPerConnection }
        onConnect?()
    }

    fileprivate func recordLabelRequest(_ request: LabelRequest) { labelRequests.append(request) }

    fileprivate func consumeThrottle() -> Bool {
        guard throttleNextExamines > 0 else { return false }
        throttleNextExamines -= 1
        return true
    }

    public func folderIndex(_ name: String) -> Int {
        folders.firstIndex { $0.name == name }!
    }

    fileprivate func recordDownload(_ uid: UInt32) throws {
        if let remaining = dropConnectionAfterBodies {
            if remaining == 0 {
                dropConnectionAfterBodies = nil
                throw IMAPError.connectionClosed("test: connection dropped")
            }
            dropConnectionAfterBodies = remaining - 1
        }
        downloadedUIDs.append(uid)
    }

    /// A small message. `messageID: nil` leaves the header out.
    public static func message(_ messageID: String?, subject: String = "Hello", body: String = "Body", size: Int = 0) -> [UInt8] {
        var headers = ["From: Sender <sender@example.com>", "Subject: \(subject)"]
        if let messageID { headers.append("Message-ID: <\(messageID)>") }
        let text = headers.joined(separator: "\r\n") + "\r\n\r\n" + body + String(repeating: "x", count: size) + "\r\n"
        return Array(text.utf8)
    }
}

public struct FakeIMAPService: IMAPService {
    public let server: FakeMailServer

    public init(server: FakeMailServer) {
        self.server = server
    }

    public func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T {
        server.startConnection()
        return try await body(FakeSession(server: server))
    }
}

public final class FakeSession: IMAPSession {
    public let server: FakeMailServer
    private var selected: Int?

    public init(server: FakeMailServer) {
        self.server = server
    }

    public var capabilities: Set<String> { server.capabilities }

    private var visibleMessages: [FakeMailServer.Message] {
        guard let selected else { return [] }
        let folder = server.folders[selected]
        let sorted = folder.messages.sorted { $0.uid < $1.uid }
        return folder.visibleLimit.map { Array(sorted.suffix($0)) } ?? sorted
    }

    public func listFolders() async throws -> [IMAPFolder] {
        server.folders.map { folder in
            IMAPFolder(name: folder.name, pathComponents: folder.name.split(separator: "/").map(String.init), attributes: folder.attributes)
        }
    }

    public func examine(_ folder: IMAPFolder) async throws -> FolderStatus {
        if server.throttleExamine || server.consumeThrottle() {
            throw IMAPError.throttled("EXAMINE Server error - Please try again later")
        }
        guard let index = server.folders.firstIndex(where: { $0.name == folder.name }) else {
            throw IMAPError.commandFailed(command: "EXAMINE", response: "No such folder")
        }
        selected = index
        let folder = server.folders[index]
        return FolderStatus(exists: folder.visibleLimit.map { min($0, folder.messages.count) } ?? folder.messages.count,
                            uidValidity: folder.uidValidity, uidNext: folder.nextUID,
                            highestModSeq: capabilities.contains("CONDSTORE") ? server.highestModSeq : nil)
    }

    public func labels(inUIDRange range: ClosedRange<UInt32>, changedSince: UInt64?) async throws -> [LabelUpdate] {
        server.recordLabelRequest(.init(range: range, changedSince: changedSince))
        if server.refuseLabelRefresh {
            throw IMAPError.commandFailed(command: "UID FETCH", response: "test: label refresh refused")
        }
        return visibleMessages
            .filter { message in range.contains(message.uid) && changedSince.map { message.modSeq > $0 } ?? true }
            .map { LabelUpdate(uid: $0.uid, labels: $0.labels) }
    }

    public func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] {
        let messages = visibleMessages
        return range.compactMap { $0 >= 1 && $0 <= messages.count ? messages[$0 - 1].uid : nil }
    }

    public func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] {
        let wanted = Set(uids)
        return visibleMessages.filter { wanted.contains($0.uid) }.map { message in
            let headerEnd = String(decoding: message.raw, as: UTF8.self).components(separatedBy: "\r\n\r\n").first ?? ""
            let fields = HeaderFields.parse(Data(headerEnd.utf8))
            return MessageMetadata(
                uid: message.uid, internalDate: message.internalDate, size: message.raw.count,
                gmailMessageID: server.capabilities.contains("X-GM-EXT-1") ? message.gmailID : nil,
                gmailLabels: message.labels, messageIDHeader: fields["message-id"],
                subject: fields["subject"].map(EncodedWords.decode), from: fields["from"].map(EncodedWords.decode)
            )
        }
    }

    public func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {
        let wanted = Set(uids)
        for message in visibleMessages where wanted.contains(message.uid) {
            try server.recordDownload(message.uid)
            let truncated = server.truncateUID == message.uid
            try receiver.beginBody(byteCount: message.raw.count + (truncated ? 10 : 0))
            // Stream in small chunks, like the real server.
            for start in stride(from: 0, to: message.raw.count, by: 7) {
                try receiver.appendBody(Data(message.raw[start..<min(start + 7, message.raw.count)]))
            }
            try receiver.finishMessage(uid: message.uid)
        }
    }
}
