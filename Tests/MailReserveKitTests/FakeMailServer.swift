// FakeMailServer.swift — an in-memory IMAP server for sync-engine unit tests. Tests change the
// mailbox between runs (add, move, delete, renumber) and can inject trouble: a connection that dies
// after N bodies, throttling, a truncated body.

import Foundation
@testable import MailReserveKit

final class FakeMailServer: @unchecked Sendable {
    // @unchecked: tests drive it from one task at a time.
    struct Message {
        var uid: UInt32
        var raw: [UInt8]
        var internalDate: Date
        var gmailID: UInt64?
        var labels: [String]
    }

    struct Folder {
        var name: String
        var attributes: [String]
        var uidValidity: UInt32
        var nextUID: UInt32 = 1
        var messages: [Message] = []
        /// Pretend EXISTS (and listing) is capped, like Yahoo's regular server.
        var visibleLimit: Int?
    }

    var folders: [Folder] = []
    var capabilities: Set<String> = ["IMAP4REV1"]
    /// Throw `connectionClosed` after this many more bodies (then reset).
    var dropConnectionAfterBodies: Int?
    var throttleExamine = false
    /// Announce more bytes than are sent for this UID (a truncated download).
    var truncateUID: UInt32?
    private(set) var downloadedUIDs: [UInt32] = []

    init(gmail: Bool = false) {
        if gmail { capabilities.insert("X-GM-EXT-1") }
    }

    func addFolder(_ name: String, attributes: [String] = [], uidValidity: UInt32 = 1) {
        folders.append(Folder(name: name, attributes: attributes, uidValidity: uidValidity))
    }

    @discardableResult
    func append(_ raw: [UInt8], to folder: String, date: Date = Date(timeIntervalSince1970: 1_735_855_389),
                gmailID: UInt64? = nil, labels: [String] = []) -> UInt32 {
        let index = folderIndex(folder)
        let uid = folders[index].nextUID
        folders[index].nextUID += 1
        folders[index].messages.append(Message(uid: uid, raw: raw, internalDate: date, gmailID: gmailID, labels: labels))
        return uid
    }

    func remove(uid: UInt32, from folder: String) {
        folders[folderIndex(folder)].messages.removeAll { $0.uid == uid }
    }

    /// Moves a message the way Yahoo does: gone from one folder, new UID in the other.
    @discardableResult
    func move(uid: UInt32, from source: String, to destination: String) -> UInt32 {
        let message = folders[folderIndex(source)].messages.first { $0.uid == uid }!
        remove(uid: uid, from: source)
        return append(message.raw, to: destination, date: message.internalDate, gmailID: message.gmailID, labels: message.labels)
    }

    /// The server rebuilt the folder: new UIDVALIDITY and all-new UIDs for the same messages.
    func renumber(_ folder: String) {
        let index = folderIndex(folder)
        folders[index].uidValidity += 1000
        folders[index].nextUID += 500
        for position in folders[index].messages.indices {
            folders[index].messages[position].uid = folders[index].nextUID
            folders[index].nextUID += 1
        }
    }

    func clearDownloads() { downloadedUIDs = [] }

    func folderIndex(_ name: String) -> Int {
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
    static func message(_ messageID: String?, subject: String = "Hello", body: String = "Body", size: Int = 0) -> [UInt8] {
        var headers = ["From: Sender <sender@example.com>", "Subject: \(subject)"]
        if let messageID { headers.append("Message-ID: <\(messageID)>") }
        let text = headers.joined(separator: "\r\n") + "\r\n\r\n" + body + String(repeating: "x", count: size) + "\r\n"
        return Array(text.utf8)
    }
}

struct FakeIMAPService: IMAPService {
    let server: FakeMailServer

    func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T {
        try await body(FakeSession(server: server))
    }
}

final class FakeSession: IMAPSession {
    let server: FakeMailServer
    private var selected: Int?

    init(server: FakeMailServer) {
        self.server = server
    }

    var capabilities: Set<String> { server.capabilities }

    private var visibleMessages: [FakeMailServer.Message] {
        guard let selected else { return [] }
        let folder = server.folders[selected]
        let sorted = folder.messages.sorted { $0.uid < $1.uid }
        return folder.visibleLimit.map { Array(sorted.suffix($0)) } ?? sorted
    }

    func listFolders() async throws -> [IMAPFolder] {
        server.folders.map { folder in
            IMAPFolder(name: folder.name, pathComponents: folder.name.split(separator: "/").map(String.init), attributes: folder.attributes)
        }
    }

    func examine(_ folder: IMAPFolder) async throws -> FolderStatus {
        if server.throttleExamine { throw IMAPError.throttled("EXAMINE Server error - Please try again later") }
        guard let index = server.folders.firstIndex(where: { $0.name == folder.name }) else {
            throw IMAPError.commandFailed(command: "EXAMINE", response: "No such folder")
        }
        selected = index
        let folder = server.folders[index]
        return FolderStatus(exists: folder.visibleLimit.map { min($0, folder.messages.count) } ?? folder.messages.count,
                            uidValidity: folder.uidValidity, uidNext: folder.nextUID)
    }

    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] {
        let messages = visibleMessages
        return range.compactMap { $0 >= 1 && $0 <= messages.count ? messages[$0 - 1].uid : nil }
    }

    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] {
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

    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {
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
