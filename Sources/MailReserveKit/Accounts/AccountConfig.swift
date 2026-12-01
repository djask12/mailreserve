// AccountConfig.swift — one mail account's settings, as stored in config.json. Never holds a
// password: those live only in the Keychain (see CredentialStore).

import Foundation

public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case invalidEmail(String)
    case missingServer(String)
    case duplicateAccount(String)
    case unknownAccount(String)
    case unsupportedVersion(Int)

    public var description: String {
        switch self {
        case .invalidEmail(let email): return "\"\(email)\" doesn't look like an email address."
        case .missingServer(let email): return "\(email) needs an IMAP server (host and port)."
        case .duplicateAccount(let email): return "\(email) is already set up."
        case .unknownAccount(let email): return "No account named \(email)."
        case .unsupportedVersion(let version):
            return "The config file is from a newer MailReserve (version \(version)). Update MailReserve."
        }
    }
}

public struct AccountConfig: Codable, Hashable, Sendable, Identifiable {
    public var email: String
    public var provider: Provider
    public var endpoint: ServerEndpoint
    /// Folders to back up. Empty means every folder except the default exclusions.
    public var includedFolders: [String]
    /// Folders never to back up, on top of the default exclusions (Spam/Junk, Trash).
    public var excludedFolders: [String]

    /// Accounts are keyed by lowercased email address.
    public var id: String { email.lowercased() }

    public init(
        email: String,
        provider: Provider,
        endpoint: ServerEndpoint? = nil,
        includedFolders: [String] = [],
        excludedFolders: [String] = []
    ) throws {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPlausibleEmail(trimmed) else { throw ConfigError.invalidEmail(email) }
        guard let endpoint = endpoint ?? provider.defaultEndpoint else { throw ConfigError.missingServer(trimmed) }
        self.email = trimmed
        self.provider = provider
        self.endpoint = endpoint
        self.includedFolders = includedFolders
        self.excludedFolders = excludedFolders
    }

    /// A light sanity check (one "@", something on both sides, a dot in the domain). The server
    /// is the real judge when we log in.
    static func isPlausibleEmail(_ value: String) -> Bool {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return false }
        return !value.contains(where: \.isWhitespace)
    }
}

