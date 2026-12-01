// FoldersCommand.swift — `mailreserve folders <email>`: see which server folders are backed up, and
// include or exclude folders by name.

import ArgumentParser
import MailReserveKit

struct Folders: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List an account's folders and which ones are backed up; change that with --include/--exclude.",
        discussion: """
            By default every folder is backed up except Spam/Junk and Trash. Gmail always backs up All Mail
            only (labels are recorded with each message).
            --include limits the backup to the folders named; --exclude skips them. Names as listed here.
            """
    )

    @Argument(help: "The account's email address.") var email: String
    @Option(help: "Back up only this folder (repeat for several).") var include: [String] = []
    @Option(help: "Don't back up this folder (repeat for several).") var exclude: [String] = []
    @Flag(help: "Go back to the default: every folder except Spam and Trash.") var reset = false

    func run() async throws {
        let env = try CLIEnvironment.current()
        var (config, account) = try env.account(email)

        if reset || !include.isEmpty || !exclude.isEmpty {
            if reset {
                account.includedFolders = []
                account.excludedFolders = []
            }
            account.includedFolders = Self.merged(account.includedFolders, include)
            account.excludedFolders = Self.merged(account.excludedFolders, exclude)
            try config.remove(account.email)
            try config.add(account)
            try env.configStore.save(config)
            env.print("Saved folder choices for \(account.email).")
        }

        let password = try env.password(for: account)
        let folders = try await env.makeService(account, password).withSession { try await $0.listFolders() }
        let selected = Set((try? FolderSelection.select(from: folders, for: account))?.map(\.folder.name) ?? [])
        for folder in folders {
            let mark = selected.contains(folder.name) ? "[x]" : "[ ]"
            let role = folder.role.map { "  (\($0.rawValue))" } ?? ""
            let note = folder.isSelectable ? "" : "  (container only)"
            env.print("\(mark) \(folder.name)\(role)\(note)")
        }
        if account.provider == .gmail {
            env.print("Gmail: All Mail holds every message once; labels are saved with each message.")
        }
    }

    /// Adds names not already present (case-insensitive), keeping order.
    static func merged(_ existing: [String], _ new: [String]) -> [String] {
        var result = existing
        for name in new where !result.contains(where: { $0.lowercased() == name.lowercased() }) {
            result.append(name)
        }
        return result
    }
}
