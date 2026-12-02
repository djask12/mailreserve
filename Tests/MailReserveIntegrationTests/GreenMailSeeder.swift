// GreenMailSeeder.swift — puts test messages into GreenMail over raw IMAP (CREATE, APPEND), so
// integration tests control exactly which bytes, dates and folders the server holds. Each test
// works in its own uniquely named folder, so tests can run in parallel against one server.

import Foundation

final class GreenMailSeeder {
    private let socket: LineSocket
    private var tag = 0

    init() throws {
        let host = try IntegrationEnvironment.requireHost()
        socket = try LineSocket(host: host, port: IntegrationEnvironment.plainPort)
        _ = try socket.readLine()  // greeting
        try command("LOGIN \"\(IntegrationEnvironment.user)\" \"\(IntegrationEnvironment.password)\"")
    }

    deinit {
        _ = try? command("LOGOUT")
    }

    /// A folder name no other test uses, e.g. "it-3F2A9C1B". GreenMail's delimiter is ".".
    static func uniqueFolder() -> String {
        "it-" + UUID().uuidString.prefix(8)
    }

    func createFolder(_ name: String) throws {
        try command("CREATE \"\(name)\"")
    }

    func deleteFolder(_ name: String) throws {
        try command("DELETE \"\(name)\"")
    }

    /// Appends one raw message with the given INTERNALDATE ("02-Jan-2025 14:03:09 -0800").
    /// Uses a non-synchronising literal (LITERAL+), so there's no wait for a continuation.
    func append(_ raw: [UInt8], to folder: String, date: String = "02-Jan-2025 14:03:09 -0800") throws {
        tag += 1
        let t = "s\(tag)"
        try socket.sendRaw(Array("\(t) APPEND \"\(folder)\" (\\Seen) \"\(date)\" {\(raw.count)+}\r\n".utf8) + raw + Array("\r\n".utf8))
        let reply = try socket.readTagged(t)
        guard reply.hasPrefix("\(t) OK") else { throw LineSocketError(description: "APPEND failed: \(reply)") }
    }

    /// Appends many messages fast: sends `window` APPENDs back to back (LITERAL+ needs no wait),
    /// then reads their replies, so seeding 100k messages takes minutes, not an hour.
    func appendMany(count: Int, to folder: String, window: Int = 200, message: (Int) -> (raw: [UInt8], date: String)) throws {
        for start in stride(from: 0, to: count, by: window) {
            var tags: [String] = []
            for n in start..<min(start + window, count) {
                let (raw, date) = message(n)
                tag += 1
                let t = "s\(tag)"
                tags.append(t)
                try socket.sendRaw(Array("\(t) APPEND \"\(folder)\" (\\Seen) \"\(date)\" {\(raw.count)+}\r\n".utf8) + raw + Array("\r\n".utf8))
            }
            for t in tags {
                let reply = try socket.readTagged(t)
                guard reply.hasPrefix("\(t) OK") else { throw LineSocketError(description: "APPEND failed: \(reply)") }
            }
        }
    }

    /// How many messages `folder` holds (STATUS), or nil if it doesn't exist.
    func messageCount(_ folder: String) throws -> Int? {
        tag += 1
        let t = "s\(tag)"
        try socket.send("\(t) STATUS \"\(folder)\" (MESSAGES)")
        var count: Int?
        while true {
            let line = try socket.readLine()
            if line.hasPrefix("* STATUS"), let range = line.range(of: "MESSAGES ") {
                count = Int(line[range.upperBound...].prefix { $0.isNumber })
            } else if line.hasPrefix("\(t) ") {
                return line.hasPrefix("\(t) OK") ? count : nil
            }
        }
    }

    @discardableResult
    private func command(_ text: String) throws -> String {
        tag += 1
        let t = "s\(tag)"
        try socket.send("\(t) \(text)")
        let reply = try socket.readTagged(t)
        guard reply.hasPrefix("\(t) OK") else { throw LineSocketError(description: "\(text.prefix(6)) failed: \(reply)") }
        return reply
    }

    /// A small RFC 5322 message. `extraBytes` adds a base64 "attachment" of that many raw bytes.
    static func message(id: String, subject: String, from: String = "Sender <sender@example.com>", extraBytes: Int = 0) -> [UInt8] {
        var lines = [
            "From: \(from)",
            "To: test@example.com",
            "Subject: \(subject)",
            "Message-ID: <\(id)>",
            "Date: Thu, 02 Jan 2025 14:03:09 -0800",
            "MIME-Version: 1.0",
        ]
        if extraBytes > 0 {
            let payload = Data((0..<extraBytes).map { UInt8($0 % 256) }).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
            lines += [
                "Content-Type: multipart/mixed; boundary=\"b1\"", "",
                "--b1", "Content-Type: text/plain; charset=utf-8", "", "Body of \(id)", "",
                "--b1", "Content-Type: application/octet-stream", "Content-Transfer-Encoding: base64",
                "Content-Disposition: attachment; filename=\"data.bin\"", "", payload, "--b1--",
            ]
        } else {
            lines += ["Content-Type: text/plain; charset=utf-8", "", "Body of \(id)"]
        }
        return Array((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
