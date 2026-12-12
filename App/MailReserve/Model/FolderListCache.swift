// FolderListCache.swift — the folder lists the Folders tab has already fetched, one per account, kept
// while the app runs. Listing folders means logging in to the mail server (and reading the password
// from the Keychain), so opening the tab again or switching back to an account shows the saved list;
// only Reload asks the server again.
//
// A list is dropped when its account is removed or its password changes, and ignored if the account
// now points at another server (changed with the CLI). AppModel owns the cache, so it outlives the
// Settings window.

import Foundation
import MailReserveKit

@MainActor
final class FolderListCache {
    private struct Entry {
        /// The server the list came from.
        var endpoint: ServerEndpoint
        var folders: [IMAPFolder]
    }

    private var entries: [String: Entry] = [:]

    /// The saved list for `account`, if there is one from the same server.
    func folders(for account: AccountConfig) -> [IMAPFolder]? {
        guard let entry = entries[account.id], entry.endpoint == account.endpoint else { return nil }
        return entry.folders
    }

    func store(_ folders: [IMAPFolder], for account: AccountConfig) {
        entries[account.id] = Entry(endpoint: account.endpoint, folders: folders)
    }

    func forget(_ accountID: String) {
        entries[accountID] = nil
    }

    /// Drops the lists of accounts that are no longer set up (removed here or with the CLI).
    func keepOnly(_ accounts: [AccountConfig]) {
        let ids = Set(accounts.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
    }
}
