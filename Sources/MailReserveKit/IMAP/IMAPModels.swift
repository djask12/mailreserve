// IMAPModels.swift — plain Swift types for what the engine needs from an IMAP server. They hide
// swift-nio-imap's types so the sync engine can be tested with a fake session.

import Foundation

/// The standard folder roles servers advertise (RFC 6154 SPECIAL-USE, plus Gmail's \Important).
/// MailReserve finds folders by role, not by name, so it works in any language.
public enum FolderRole: String, Codable, Sendable {
    case all = "\\All"
    case archive = "\\Archive"
    case drafts = "\\Drafts"
    case flagged = "\\Flagged"
    case important = "\\Important"
    case junk = "\\Junk"
    case sent = "\\Sent"
    case trash = "\\Trash"

    /// The role named by a LIST attribute such as "\Junk" (case-insensitive), if any.
    public init?(attribute: String) {
        let lowered = attribute.lowercased()
        guard let role = Self.allCases.first(where: { $0.rawValue.lowercased() == lowered }) else { return nil }
        self = role
    }
}

extension FolderRole: CaseIterable {}

public struct IMAPFolder: Hashable, Sendable {
    /// Readable name with the server's delimiter, e.g. "2025 Mail/Q1" or "[Gmail]/All Mail".
    public var name: String
    /// The name split on the delimiter, e.g. ["2025 Mail", "Q1"]. Used for the archive folder tree.
    public var pathComponents: [String]
    /// LIST attributes as the server sent them ("\HasNoChildren", "\All", ...).
    public var attributes: [String]
    /// The server's own encoded name (modified UTF-7), used verbatim in commands.
    public var encodedName: [UInt8]

    public init(name: String, pathComponents: [String]? = nil, attributes: [String] = [], encodedName: [UInt8]? = nil) {
        self.name = name
        self.pathComponents = pathComponents ?? [name]
        self.attributes = attributes
        self.encodedName = encodedName ?? Array(name.utf8)
    }

    public var role: FolderRole? {
        attributes.lazy.compactMap(FolderRole.init(attribute:)).first
    }

    /// False for container-only folders (\Noselect, \NonExistent) that hold no messages.
    public var isSelectable: Bool {
        !attributes.contains { ["\\noselect", "\\nonexistent"].contains($0.lowercased()) }
    }
}

/// What EXAMINE reports about a folder.
public struct FolderStatus: Equatable, Sendable {
    public var exists: Int
    public var uidValidity: UInt32?
    public var uidNext: UInt32?
    /// HIGHESTMODSEQ (CONDSTORE, RFC 7162): goes up whenever anything in the folder changes. Only
    /// reported by servers that support CONDSTORE, such as Gmail.
    public var highestModSeq: UInt64?

    public init(exists: Int, uidValidity: UInt32?, uidNext: UInt32? = nil, highestModSeq: UInt64? = nil) {
        self.exists = exists
        self.uidValidity = uidValidity
        self.uidNext = uidNext
        self.highestModSeq = highestModSeq
    }
}

/// A message's current Gmail labels, from a label refresh.
public struct LabelUpdate: Equatable, Sendable {
    public var uid: UInt32
    public var labels: [String]

    public init(uid: UInt32, labels: [String]) {
        self.uid = uid
        self.labels = labels
    }
}

/// Everything the engine needs to decide whether, where and how to store a message, fetched
/// before any body is downloaded.
public struct MessageMetadata: Equatable, Sendable {
    public var uid: UInt32
    /// When the server received the message (INTERNALDATE).
    public var internalDate: Date
    public var size: Int
    public var gmailMessageID: UInt64?
    public var gmailLabels: [String]
    /// Raw Message-ID header value, if the message has one.
    public var messageIDHeader: String?
    /// Subject and From, decoded from RFC 2047 encoded-words.
    public var subject: String?
    public var from: String?

    public init(
        uid: UInt32, internalDate: Date, size: Int, gmailMessageID: UInt64? = nil, gmailLabels: [String] = [],
        messageIDHeader: String? = nil, subject: String? = nil, from: String? = nil
    ) {
        self.uid = uid
        self.internalDate = internalDate
        self.size = size
        self.gmailMessageID = gmailMessageID
        self.gmailLabels = gmailLabels
        self.messageIDHeader = messageIDHeader
        self.subject = subject
        self.from = from
    }

    /// The identity this message would have, short of hashing its body: Gmail ID, then Message-ID.
    public var headerIdentity: MessageIdentity? {
        if let gmailMessageID { return .gmail(gmailMessageID) }
        return messageIDHeader.flatMap(MessageIdentity.init(messageIDHeader:))
    }
}

public enum IMAPError: Error, Equatable, CustomStringConvertible {
    /// The server rejected the username or app password.
    case authenticationFailed(String)
    /// The server asked us to come back later ("try again later", [UNAVAILABLE]). Not a failure:
    /// back off and resume.
    case throttled(String)
    case commandFailed(command: String, response: String)
    case connectionClosed(String?)
    case unexpectedGreeting(String)

    public var description: String {
        switch self {
        case .authenticationFailed(let text):
            return "The server rejected the login (\(text)). Check the app password."
        case .throttled(let text):
            return "The server asked MailReserve to try again later (\(text))."
        case .commandFailed(let command, let response):
            return "\(command) failed: \(response)"
        case .connectionClosed(let reason):
            return "The server closed the connection" + (reason.map { " (\($0))" } ?? "") + "."
        case .unexpectedGreeting(let text):
            return "The server didn't greet with OK: \(text)"
        }
    }

    /// Classifies a NO/BAD reply. Yahoo throttles with "NO ... Server error - Please try again later".
    static func fromRejection(command: String, text: String, code: String?) -> IMAPError {
        let lowered = text.lowercased()
        if code?.uppercased() == "UNAVAILABLE" || lowered.contains("try again later") {
            return .throttled(text)
        }
        if command == "LOGIN" { return .authenticationFailed(text) }
        return .commandFailed(command: command, response: text)
    }
}

/// How to secure the connection.
public enum TLSMode: Sendable, Equatable {
    /// Implicit TLS (port 993) with full certificate verification. Always used for real accounts.
    case tls
    /// No encryption. Only for the local GreenMail test server; account configs can't select it.
    case plaintextForTesting
}

public struct IMAPConnectionSettings: Sendable {
    public var endpoint: ServerEndpoint
    public var username: String
    public var password: String
    public var tls: TLSMode
    /// Close the connection if the server sends nothing for this long.
    public var idleTimeout: Duration

    public init(endpoint: ServerEndpoint, username: String, password: String, tls: TLSMode = .tls,
                idleTimeout: Duration = .seconds(120)) {
        self.endpoint = endpoint
        self.username = username
        self.password = password
        self.tls = tls
        self.idleTimeout = idleTimeout
    }
}
