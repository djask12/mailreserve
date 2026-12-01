// AppConfig.swift — everything in config.json: the archive destination and the accounts.

public struct AppConfig: Codable, Equatable, Sendable {
    /// Bumped when the file format changes incompatibly.
    public static let currentVersion = 1

    public var version: Int
    /// Folder where the .eml archive lives (internal disk, external drive or NAS share).
    public var destination: String?
    public var accounts: [AccountConfig]

    public init(destination: String? = nil, accounts: [AccountConfig] = []) {
        self.version = Self.currentVersion
        self.destination = destination
        self.accounts = accounts
    }

    public func account(_ email: String) -> AccountConfig? {
        accounts.first { $0.id == email.lowercased() }
    }

    public mutating func add(_ account: AccountConfig) throws {
        guard self.account(account.email) == nil else { throw ConfigError.duplicateAccount(account.email) }
        accounts.append(account)
    }

    public mutating func remove(_ email: String) throws {
        guard let index = accounts.firstIndex(where: { $0.id == email.lowercased() }) else {
            throw ConfigError.unknownAccount(email)
        }
        accounts.remove(at: index)
    }
}
