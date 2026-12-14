// AccountsModel.swift — the Accounts tab: the accounts in config.json (including ones added with the
// CLI) and removing them. Adding and changing passwords happen in AccountEditorModel. Removing an
// account or changing its password drops its saved folder list (FolderListCache).
//
// Listing never reads the Keychain: that could make macOS ask for permission just to show a list.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class AccountsModel {
    private(set) var accounts: [AccountConfig] = []
    /// Why the list couldn't be read or an account couldn't be removed.
    private(set) var error: String?

    private let environment: AppEnvironment
    private let folderLists: FolderListCache
    /// Called after a change, so the menu bar can update.
    private let onChange: @MainActor () -> Void

    init(environment: AppEnvironment, folderLists: FolderListCache = FolderListCache(), onChange: @escaping @MainActor () -> Void = {}) {
        self.environment = environment
        self.folderLists = folderLists
        self.onChange = onChange
    }

    func load() {
        do {
            accounts = try environment.configStore.load().accounts
            error = nil
        } catch {
            accounts = []
            self.error = String(describing: error)
        }
    }

    /// A new editor for the Add Account sheet.
    func makeAddEditor() -> AccountEditorModel {
        AccountEditorModel(mode: .add, environment: environment)
    }

    func makePasswordEditor(for account: AccountConfig) -> AccountEditorModel {
        AccountEditorModel(mode: .changePassword(account), environment: environment)
    }

    /// Call after `editor` saved.
    func didSave(_ editor: AccountEditorModel) {
        // A new password may see other folders (or none, if it belongs to someone else).
        if case .changePassword(let account) = editor.mode {
            folderLists.forget(account.id)
        }
        load()
        onChange()
    }

    /// Removes the account and its saved password. Its mail stays in the archive.
    func remove(_ account: AccountConfig) {
        do {
            try environment.accountSetup.remove(account.email)
            folderLists.forget(account.id)
            load()
            onChange()
        } catch {
            self.error = String(describing: error)
        }
    }

    static func serverDescription(_ account: AccountConfig) -> String {
        switch account.provider {
        case .gmail, .yahoo: return account.provider.displayName
        case .imap: return "\(account.endpoint.host):\(account.endpoint.port)"
        }
    }
}
