// FoldersModel.swift — the Folders tab: an account's folders as the server lists them, which ones are
// backed up, and switching them on or off. The rules are FolderChoices', the same as
// `mailreserve folders`.
//
// Showing the folders means logging in, so each account's list is fetched once and kept in a
// FolderListCache while the app runs; Reload fetches it again. Gmail has nothing to choose: it is
// backed up from All Mail.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class FoldersModel {
    private(set) var accounts: [AccountConfig] = []
    /// The account whose folders are shown (its `id`).
    var selectedID: String?
    private(set) var rows: [FolderRow] = []
    private(set) var isLoading = false
    /// Shown instead of (or above) the list: why it's empty, or what went wrong.
    private(set) var message: String?

    /// The server's folders for the selected account, as last loaded.
    private var serverFolders: [IMAPFolder] = []
    private let environment: AppEnvironment
    private let cache: FolderListCache
    private let onChange: @MainActor () -> Void

    init(environment: AppEnvironment, cache: FolderListCache = FolderListCache(), onChange: @escaping @MainActor () -> Void = {}) {
        self.environment = environment
        self.cache = cache
        self.onChange = onChange
    }

    var selectedAccount: AccountConfig? {
        accounts.first { $0.id == selectedID }
    }

    /// Explains Gmail: there's nothing to tick.
    var gmailNote: String? {
        guard selectedAccount?.provider == .gmail else { return nil }
        return "Gmail is backed up from All Mail, which holds every message once. Labels are kept in the index, so there are no folders to choose."
    }

    /// Re-reads the accounts and keeps the selection if that account still exists.
    func loadAccounts() {
        accounts = (try? environment.configStore.load().accounts) ?? []
        cache.keepOnly(accounts)
        if selectedAccount == nil {
            selectedID = accounts.first?.id
        }
        if accounts.isEmpty {
            rows = []
            message = "Add an account first."
        }
    }

    /// Shows the selected account's folders: the saved list if there is one, otherwise (or with
    /// `reload`) by logging in and asking the server.
    func loadFolders(reload: Bool = false) async {
        guard let account = selectedAccount else { return }
        if !reload, let folders = cache.folders(for: account) {
            show(folders, for: account)
            return
        }
        isLoading = true
        message = nil
        defer { isLoading = false }
        let environment = self.environment
        // Off the main thread: reading the Keychain can wait on a macOS permission dialog.
        let result = await Task.detached { () -> Result<[IMAPFolder], Error> in
            do {
                guard let password = try environment.credentials.password(for: account.email) else {
                    throw EditorError("No app password is saved for \(account.email). Use Change Password in Accounts.")
                }
                return .success(try await environment.accountSetup.testConnection(account, password: password))
            } catch {
                return .failure(error)
            }
        }.value
        // The user may have picked another account while this one loaded.
        guard selectedID == account.id else { return }
        switch result {
        case .success(let folders):
            cache.store(folders, for: account)
            show(folders, for: account)
        case .failure(let error):
            serverFolders = []
            rows = []
            message = "Couldn't list the folders: \(error)"
        }
    }

    private func show(_ folders: [IMAPFolder], for account: AccountConfig) {
        serverFolders = folders
        rows = FolderChoices.rows(for: folders, account: account)
        message = nil
    }

    /// Switches one folder on or off and saves the choice to config.json.
    func setBackedUp(_ name: String, _ backedUp: Bool) {
        guard let id = selectedID else { return }
        do {
            // Start from the file, not from memory, so a change made with the CLI isn't lost.
            var config = try environment.configStore.load()
            guard let account = config.account(id) else { throw ConfigError.unknownAccount(id) }
            let updated = FolderChoices.setting(name, backedUp: backedUp, in: account, allFolders: serverFolders)
            try config.update(updated)
            try environment.configStore.save(config)
            accounts = config.accounts
            rows = FolderChoices.rows(for: serverFolders, account: updated)
            onChange()
        } catch {
            message = "Couldn't save the folder choice: \(error)"
        }
    }

    /// The small grey text after a folder's name.
    static func detail(for row: FolderRow) -> String? {
        if !row.isSelectable { return "holds only other folders" }
        switch row.role {
        // Spam and Trash can only be backed up through an include list (`mailreserve folders --include`).
        case .junk?: return row.canToggle ? "spam" : "spam, skipped"
        case .trash?: return row.canToggle ? "trash" : "trash, skipped"
        default: return nil
        }
    }
}
