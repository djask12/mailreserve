// AccountSetup.swift — adding and removing mail accounts, shared by the CLI (`mailreserve account`)
// and the app's Accounts settings, so both check and save accounts the same way.
//
// Adding is split into steps so a caller can ask for the password and show progress in between:
//   1. newAccount: check the address and server, and that the account isn't already set up;
//   2. appPassword: tidy up what was typed and check it looks like an app password;
//   3. testConnection (optional): log in and list the folders;
//   4. save: password into the credential store first, then the account into config.json.
// Saving the password first means config.json never lists an account whose password is missing.

import Foundation

public enum AccountSetupError: Error, Equatable, CustomStringConvertible {
    case noPassword
    /// Gmail and Yahoo app passwords are 16 lowercase letters; this one isn't.
    case notAnAppPassword(provider: Provider, length: Int)

    public var description: String {
        switch self {
        case .noPassword:
            return "No password entered."
        case .notAnAppPassword(let provider, let length):
            return "That isn't an app password: \(provider.displayName) app passwords are 16 lowercase letters "
                + "(you entered \(length) characters). Create one as described in the README and enter it."
        }
    }
}

public struct AccountSetup: Sendable {
    public let configStore: ConfigStore
    public let credentials: any CredentialStore
    public let makeService: BackupRunner.ServiceFactory

    public init(configStore: ConfigStore, credentials: any CredentialStore, makeService: @escaping BackupRunner.ServiceFactory) {
        self.configStore = configStore
        self.credentials = credentials
        self.makeService = makeService
    }

    /// A new, not yet saved account. Throws if the address or server is invalid, or the account
    /// already exists. `endpoint` is required for generic IMAP; Gmail and Yahoo use their presets.
    public func newAccount(provider: Provider, email: String, endpoint: ServerEndpoint? = nil) throws -> AccountConfig {
        let account = try AccountConfig(email: email, provider: provider, endpoint: endpoint)
        if try configStore.load().account(account.email) != nil {
            throw ConfigError.duplicateAccount(account.email)
        }
        return account
    }

    /// The password to store: spaces removed (Google shows them in groups of four), and checked to
    /// look like an app password unless `allowUnusual` is set.
    public static func appPassword(_ typed: String?, for provider: Provider, allowUnusual: Bool = false) throws -> String {
        let password = AppPassword.normalize(typed ?? "")
        guard !password.isEmpty else { throw AccountSetupError.noPassword }
        if !allowUnusual && !AppPassword.looksValid(password, for: provider) {
            throw AccountSetupError.notAnAppPassword(provider: provider, length: password.count)
        }
        return password
    }

    /// Logs in and lists the folders, proving the server, address and password work. Nothing is saved.
    public func testConnection(_ account: AccountConfig, password: String) async throws -> [IMAPFolder] {
        try await makeService(account, password).withSession { try await $0.listFolders() }
    }

    /// Saves the password, then adds the account to config.json. Returns the updated config.
    @discardableResult
    public func save(_ account: AccountConfig, password: String) throws -> AppConfig {
        var config = try configStore.load()
        if config.account(account.email) != nil { throw ConfigError.duplicateAccount(account.email) }
        try credentials.setPassword(password, for: account.email)
        try config.add(account)
        try configStore.save(config)
        return config
    }

    /// Replaces an existing account's password (for example after creating a new app password).
    public func changePassword(_ password: String, for email: String) throws {
        guard let account = try configStore.load().account(email) else { throw ConfigError.unknownAccount(email) }
        try credentials.setPassword(password, for: account.email)
    }

    /// Removes the account and its saved password. Mail already in the archive is kept.
    @discardableResult
    public func remove(_ email: String) throws -> AppConfig {
        var config = try configStore.load()
        guard let account = config.account(email) else { throw ConfigError.unknownAccount(email) }
        try config.remove(account.email)
        try configStore.save(config)
        try credentials.removePassword(for: account.email)
        return config
    }
}

extension Provider {
    /// The provider's name as people write it.
    public var displayName: String {
        switch self {
        case .gmail: return "Gmail"
        case .yahoo: return "Yahoo"
        case .imap: return "IMAP"
        }
    }
}
