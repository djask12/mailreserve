// FolderSelection.swift — decides which server folders an account backs up, and where each one goes
// in the archive. Folders are recognised by role (\All, \Junk, \Trash), never by name, so this works
// whatever language the mailbox is in.

public struct SelectedFolder: Equatable, Sendable {
    public var folder: IMAPFolder
    /// Folder path inside the account's archive directory.
    public var archivePath: [String]
}

public enum FolderSelectionError: Error, Equatable, CustomStringConvertible {
    case gmailAllMailMissing

    public var description: String {
        switch self {
        case .gmailAllMailMissing:
            return "Gmail's All Mail folder isn't visible over IMAP. In Gmail settings > Labels, tick \"Show in IMAP\" for All Mail."
        }
    }
}

public enum FolderSelection {
    /// Roles never backed up unless the user asks for them by name.
    static let excludedRoles: Set<FolderRole> = [.junk, .trash]

    public static func select(from folders: [IMAPFolder], for account: AccountConfig) throws -> [SelectedFolder] {
        if account.provider.syncStrategy == .allMailOnly {
            // Gmail: every message is in All Mail exactly once; labels are recorded separately.
            guard let allMail = folders.first(where: { $0.role == .all && $0.isSelectable }) else {
                throw FolderSelectionError.gmailAllMailMissing
            }
            return [SelectedFolder(folder: allMail, archivePath: ArchiveLayout.gmailFolderPath)]
        }

        let included = Set(account.includedFolders.map { $0.lowercased() })
        let excluded = Set(account.excludedFolders.map { $0.lowercased() })
        return folders.filter { folder in
            let name = folder.name.lowercased()
            guard folder.isSelectable, !excluded.contains(name) else { return false }
            if !included.isEmpty { return included.contains(name) }
            return folder.role.map { !excludedRoles.contains($0) } ?? true
        }
        .map { SelectedFolder(folder: $0, archivePath: $0.pathComponents) }
    }
}
