// FolderChoices.swift — which of an account's server folders are backed up, and changing that.
// Shared by `mailreserve folders` and the app's Folders settings.
//
// An account stores its choice in one of two ways (see FolderSelection):
//   - exclude mode (includedFolders empty): every folder except Spam/Trash and the excluded ones;
//   - include mode (includedFolders set): only the folders listed.
// Gmail always backs up All Mail only, so its folders can't be ticked on or off.

public struct FolderRow: Equatable, Sendable {
    public var name: String
    public var role: FolderRole?
    /// False for "container" folders that hold other folders but no mail.
    public var isSelectable: Bool
    public var isBackedUp: Bool
    /// Whether the user can switch this folder on or off (see `FolderChoices.canToggle`).
    public var canToggle: Bool
}

public enum FolderChoices {
    /// One row per server folder, in server order.
    public static func rows(for folders: [IMAPFolder], account: AccountConfig) -> [FolderRow] {
        let selected = Set((try? FolderSelection.select(from: folders, for: account))?.map(\.folder.name) ?? [])
        return folders.map { folder in
            FolderRow(
                name: folder.name, role: folder.role, isSelectable: folder.isSelectable,
                isBackedUp: selected.contains(folder.name), canToggle: canToggle(folder, account: account)
            )
        }
    }

    /// Gmail folders and containers can't be toggled. In exclude mode Spam and Trash can't be turned
    /// on either: they are only backed up when named in an include list (`mailreserve folders --include`).
    public static func canToggle(_ folder: IMAPFolder, account: AccountConfig) -> Bool {
        guard account.provider.syncStrategy == .folderTree, folder.isSelectable else { return false }
        if account.includedFolders.isEmpty, let role = folder.role, FolderSelection.excludedRoles.contains(role) {
            return false
        }
        return true
    }

    /// The CLI's --include / --exclude / --reset: reset first, then add the names given.
    public static func applying(include: [String], exclude: [String], reset: Bool, to account: AccountConfig) -> AccountConfig {
        var account = account
        if reset {
            account.includedFolders = []
            account.excludedFolders = []
        }
        account.includedFolders = merged(account.includedFolders, include)
        account.excludedFolders = merged(account.excludedFolders, exclude)
        return account
    }

    /// Switches one folder on or off (the app's tick boxes). `allFolders` is the server's folder list,
    /// needed when the last folder of an include list is switched off.
    public static func setting(_ name: String, backedUp: Bool, in account: AccountConfig, allFolders: [IMAPFolder]) -> AccountConfig {
        guard account.provider.syncStrategy == .folderTree else { return account }
        var account = account
        if account.includedFolders.isEmpty {
            // Exclude mode.
            account.excludedFolders = backedUp
                ? removing(name, from: account.excludedFolders)
                : merged(account.excludedFolders, [name])
        } else if backedUp {
            account.includedFolders = merged(account.includedFolders, [name])
        } else {
            account.includedFolders = removing(name, from: account.includedFolders)
            if account.includedFolders.isEmpty {
                // An empty include list means "every folder". Switching off the last one must mean
                // "none", so exclude everything instead.
                account.excludedFolders = merged(account.excludedFolders, allFolders.filter(\.isSelectable).map(\.name))
            }
        }
        return account
    }

    /// Adds names not already present (case-insensitive), keeping order.
    public static func merged(_ existing: [String], _ new: [String]) -> [String] {
        var result = existing
        for name in new where !result.contains(where: { $0.lowercased() == name.lowercased() }) {
            result.append(name)
        }
        return result
    }

    static func removing(_ name: String, from names: [String]) -> [String] {
        names.filter { $0.lowercased() != name.lowercased() }
    }
}
