// AppConfig.swift — everything in config.json: the archive destination, the accounts and the
// backup schedule.
//
// New fields are optional, so a config.json written by an older MailReserve still loads and
// `version` only changes for incompatible formats.

import Foundation

public struct AppConfig: Codable, Equatable, Sendable {
    /// Bumped when the file format changes incompatibly.
    public static let currentVersion = 1

    public var version: Int
    /// Folder where the .eml archive lives (internal disk, external drive or NAS share).
    public private(set) var destination: String?
    /// A macOS bookmark for `destination`, saved by the app. It finds the folder again if it is renamed
    /// or its drive or NAS share comes back under a different /Volumes name. Only valid together with
    /// the `destination` it was made for; `setDestination` keeps the two in step.
    public private(set) var destinationBookmark: Data?
    public var accounts: [AccountConfig]
    /// Automatic backups run by the app; nil until the user sets one up.
    public var schedule: BackupSchedule?

    public init(destination: String? = nil, accounts: [AccountConfig] = []) {
        self.version = Self.currentVersion
        self.destination = destination
        self.accounts = accounts
    }

    /// Sets the backup folder. A bookmark from an earlier folder is dropped, so the CLI changing the
    /// path can never leave the app following an old bookmark.
    public mutating func setDestination(_ path: String?, bookmark: Data? = nil) {
        destination = path
        destinationBookmark = path == nil ? nil : bookmark
    }

    public func account(_ email: String) -> AccountConfig? {
        accounts.first { $0.id == email.lowercased() }
    }

    public mutating func add(_ account: AccountConfig) throws {
        guard self.account(account.email) == nil else { throw ConfigError.duplicateAccount(account.email) }
        accounts.append(account)
    }

    /// Replaces the stored settings of an existing account, keeping its place in the list.
    public mutating func update(_ account: AccountConfig) throws {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else {
            throw ConfigError.unknownAccount(account.email)
        }
        accounts[index] = account
    }

    public mutating func remove(_ email: String) throws {
        guard let index = accounts.firstIndex(where: { $0.id == email.lowercased() }) else {
            throw ConfigError.unknownAccount(email)
        }
        accounts.remove(at: index)
    }
}
