// MessageIdentity.swift — what makes two downloaded messages "the same message", so each one is
// stored once even when it appears in several folders or labels.
//
// Preference order: Gmail's X-GM-MSGID (unique per message in the account), then the Message-ID
// header, then a SHA-256 of the raw bytes for the rare message with no Message-ID.

import Crypto
import Foundation

public enum MessageIdentity: Hashable, Sendable {
    case gmail(UInt64)
    case messageID(String)
    case contentHash(String)

    /// Builds an identity from a raw Message-ID header value, or nil when it's empty. Surrounding
    /// whitespace and angle brackets are dropped; case is kept (the left part is case-sensitive).
    public init?(messageIDHeader raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<") && value.hasSuffix(">") { value = String(value.dropFirst().dropLast()) }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        self = .messageID(value)
    }

    /// Identity from the message's raw bytes, used when there is no Message-ID.
    public static func contentHash<D: DataProtocol>(of bytes: D) -> MessageIdentity {
        .contentHash(SHA256.hash(data: bytes).hexString)
    }

    /// Stable text form stored in the index, e.g. "gmail:1826703174357283193".
    public var key: String {
        switch self {
        case .gmail(let id): return "gmail:\(id)"
        case .messageID(let id): return "mid:\(id)"
        case .contentHash(let hash): return "sha256:\(hash)"
        }
    }

    /// Parses `key` back; nil for anything else.
    public init?(key: String) {
        if key.hasPrefix("gmail:"), let id = UInt64(key.dropFirst(6)) {
            self = .gmail(id)
        } else if key.hasPrefix("mid:"), key.count > 4 {
            self = .messageID(String(key.dropFirst(4)))
        } else if key.hasPrefix("sha256:"), key.count == 7 + 64 {
            self = .contentHash(String(key.dropFirst(7)))
        } else {
            return nil
        }
    }

    /// First 8 hex digits of SHA-256(key): short, stable, and good enough to keep file names apart.
    public var shortHash: String {
        String(SHA256.hash(data: Data(key.utf8)).hexString.prefix(8))
    }
}

extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
