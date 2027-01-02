// DemoMailServer.swift — a pretend mail server that lives in memory, for UI tests and the app's own
// tests (Debug builds only; Release builds leave this file out). A few folders of tiny messages and
// one accepted password, so the app can be clicked through without a real account or network.

#if DEBUG
import Foundation
import MailReserveKit

final class DemoMailServer: @unchecked Sendable {
    // @unchecked: all access to the mutable state goes through `lock`.
    /// The only password the demo server accepts (shaped like a Gmail/Yahoo app password).
    static let password = "abcdabcdabcdabcd"

    struct Folder {
        var name: String
        var attributes: [String] = []
        var messages: [[UInt8]] = []
    }

    private let lock = NSLock()
    private var storedFolders: [Folder]
    /// How long each message takes to "download", so tests can press Stop mid-backup.
    private var storedDelay: Duration = .zero

    init(folders: [Folder]) {
        storedFolders = folders
    }

    /// INBOX with `count` messages, Sent with one, and Spam (skipped by default).
    static func sample(inboxCount count: Int = 3) -> DemoMailServer {
        DemoMailServer(folders: [
            Folder(name: "INBOX", messages: count > 0 ? (1...count).map { message(number: $0) } : []),
            Folder(name: "Sent", attributes: ["\\Sent"], messages: [message(number: 1000)]),
            Folder(name: "Spam", attributes: ["\\Junk"], messages: [message(number: 2000)]),
        ])
    }

    /// A small, valid message with a unique Message-ID.
    static func message(number: Int) -> [UInt8] {
        Array("""
            From: Demo Sender <sender@example.com>\r
            To: you@example.com\r
            Subject: Demo message \(number)\r
            Date: Thu, 02 Jan 2025 14:03:09 -0800\r
            Message-ID: <demo-\(number)@example.com>\r
            \r
            This is demo message \(number).\r

            """.utf8)
    }

    /// An email with a picture on a server. Nothing answers at that address, so tests stay off the internet.
    static let newsletter = Array("""
        From: Garden News <news@example.com>\r
        To: you@example.com\r
        Subject: Spring news\r
        Date: Thu, 02 Jan 2025 14:03:09 -0800\r
        Message-ID: <newsletter@example.com>\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>Tulips are up.</p><img src="https://127.0.0.1:1/tulip.png" width="40" height="40">\r

        """.utf8)

    /// An email with a document, and a script that says it's one.
    static let invoice = Array("""
        From: Billing <billing@example.com>\r
        To: you@example.com\r
        Subject: Your invoice\r
        Date: Thu, 02 Jan 2025 14:03:09 -0800\r
        Message-ID: <invoice@example.com>\r
        Content-Type: multipart/mixed; boundary="part"\r
        \r
        --part\r
        Content-Type: text/plain\r
        \r
        Please find it attached.\r
        --part\r
        Content-Type: text/plain; name="../invoice.txt"\r
        Content-Disposition: attachment; filename="../invoice.txt"\r
        Content-Transfer-Encoding: base64\r
        \r
        VG90YWw6IDQy\r
        --part\r
        Content-Type: application/pdf; name="invoice.pdf.command"\r
        Content-Disposition: attachment; filename="invoice.pdf.command"\r
        \r
        echo no\r
        --part--\r

        """.utf8)

    var folders: [Folder] {
        get { lock.withLock { storedFolders } }
        set { lock.withLock { storedFolders = newValue } }
    }

    var delayPerMessage: Duration {
        get { lock.withLock { storedDelay } }
        set { lock.withLock { storedDelay = newValue } }
    }

    /// Opens sessions on this server, checking the password like a real one would.
    func service(password: String) -> some IMAPService {
        DemoMailService(server: self, password: password)
    }
}

private struct DemoMailService: IMAPService {
    let server: DemoMailServer
    let password: String

    func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T {
        guard password == DemoMailServer.password else {
            throw IMAPError.authenticationFailed("Invalid credentials (demo server)")
        }
        return try await body(DemoSession(server: server))
    }
}

/// UIDs are 1...n in each folder; the examined folder's messages are served from the server.
private final class DemoSession: IMAPSession {
    let server: DemoMailServer
    private var selected: DemoMailServer.Folder?

    init(server: DemoMailServer) {
        self.server = server
    }

    var capabilities: Set<String> { ["IMAP4REV1"] }

    func listFolders() async throws -> [IMAPFolder] {
        server.folders.map { IMAPFolder(name: $0.name, attributes: $0.attributes) }
    }

    func examine(_ folder: IMAPFolder) async throws -> FolderStatus {
        guard let match = server.folders.first(where: { $0.name == folder.name }) else {
            throw IMAPError.commandFailed(command: "EXAMINE", response: "No such folder")
        }
        selected = match
        return FolderStatus(exists: match.messages.count, uidValidity: 1, uidNext: UInt32(match.messages.count + 1))
    }

    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] {
        let count = selected?.messages.count ?? 0
        return range.filter { $0 >= 1 && $0 <= count }.map(UInt32.init)
    }

    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] {
        uids.compactMap { uid in
            guard let raw = body(uid) else { return nil }
            let header = String(decoding: raw, as: UTF8.self).components(separatedBy: "\r\n\r\n").first ?? ""
            let fields = HeaderFields.parse(Data(header.utf8))
            return MessageMetadata(
                uid: uid, internalDate: Date(timeIntervalSince1970: 1_735_855_389), size: raw.count,
                messageIDHeader: fields["message-id"], subject: fields["subject"], from: fields["from"]
            )
        }
    }

    func labels(inUIDRange range: ClosedRange<UInt32>, changedSince: UInt64?) async throws -> [LabelUpdate] {
        []
    }

    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {
        for uid in uids {
            guard let raw = body(uid) else { continue }
            let delay = server.delayPerMessage
            if delay > .zero { try await Task.sleep(for: delay) }
            try receiver.beginBody(byteCount: raw.count)
            try receiver.appendBody(Data(raw))
            try receiver.finishMessage(uid: uid)
        }
    }

    private func body(_ uid: UInt32) -> [UInt8]? {
        guard let messages = selected?.messages, uid >= 1, Int(uid) <= messages.count else { return nil }
        return messages[Int(uid) - 1]
    }
}
#endif
