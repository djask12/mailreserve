// Provider.swift — the kinds of mail account MailReserve knows, with their server presets.

/// An IMAP server address. MailReserve always connects with TLS.
public struct ServerEndpoint: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int = 993) {
        self.host = host
        self.port = port
    }
}

/// How an account's mail is laid out on disk.
public enum SyncStrategy: String, Codable, Sendable {
    /// Gmail: back up only the `\All` folder (All Mail) once; labels live in the index.
    case allMailOnly
    /// Everyone else: mirror the folder tree.
    case folderTree
}

public enum Provider: String, Codable, Sendable, CaseIterable {
    case gmail
    case yahoo
    /// Any other IMAP server; the user supplies host and port.
    case imap

    /// Server preset, or nil when the user must supply one.
    public var defaultEndpoint: ServerEndpoint? {
        switch self {
        case .gmail:
            return ServerEndpoint(host: "imap.gmail.com")
        case .yahoo:
            // Yahoo's documented server for downloading mail (help.yahoo.com/kb/SLN28681.html).
            // The regular imap.mail.yahoo.com shows only the newest 10,000 messages per folder;
            // this one shows up to ~100,000 (confirmed on the owner's account, 2026-10-28).
            return ServerEndpoint(host: "export.imap.mail.yahoo.com")
        case .imap:
            return nil
        }
    }

    public var syncStrategy: SyncStrategy {
        self == .gmail ? .allMailOnly : .folderTree
    }

    /// Gmail and Yahoo app passwords are always 16 lowercase letters.
    public var hasKnownAppPasswordShape: Bool {
        self == .gmail || self == .yahoo
    }
}
