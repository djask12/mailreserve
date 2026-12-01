// CredentialStore.swift — where app passwords are kept. Production uses the macOS Keychain
// (KeychainCredentialStore); tests use InMemoryCredentialStore. Passwords never touch config.json,
// logs or the index.

import Foundation

public protocol CredentialStore: Sendable {
    /// The stored password, or nil when there is none.
    func password(for email: String) throws -> String?
    /// Stores or replaces the password.
    func setPassword(_ password: String, for email: String) throws
    func removePassword(for email: String) throws
}

/// Keeps passwords in memory only. For tests.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    // @unchecked: all access to `passwords` goes through `lock`.
    private let lock = NSLock()
    private var passwords: [String: String] = [:]

    public init() {}

    public func password(for email: String) throws -> String? {
        lock.withLock { passwords[email.lowercased()] }
    }

    public func setPassword(_ password: String, for email: String) throws {
        lock.withLock { passwords[email.lowercased()] = password }
    }

    public func removePassword(for email: String) throws {
        lock.withLock { _ = passwords.removeValue(forKey: email.lowercased()) }
    }
}

/// Helpers for app passwords as people type or paste them.
public enum AppPassword {
    /// Google shows app passwords in groups of four ("abcd efgh ijkl mnop"); the spaces aren't part
    /// of the password. Pasting can also bring invisible whitespace along.
    public static func normalize(_ raw: String) -> String {
        raw.filter { !$0.isWhitespace }
    }

    /// Whether `password` has the shape of a Gmail or Yahoo app password (16 lowercase letters).
    /// The first real Gmail attempt failed on a 64-character pasted value; checking up front turns
    /// Google's bare "Invalid credentials" into a useful hint.
    public static func looksValid(_ password: String, for provider: Provider) -> Bool {
        guard provider.hasKnownAppPasswordShape else { return !password.isEmpty }
        return password.count == 16 && password.allSatisfy { ("a"..."z").contains($0) }
    }
}
