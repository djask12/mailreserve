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
            account = FolderChoices.applying(include: include, exclude: exclude, reset: reset, to: account)
            try config.update(account)
            try env.configStore.save(config)
            env.print("Saved folder choices for \(account.email).")
        }

        let password = try env.password(for: account)
        let folders = try await env.makeService(account, password).withSession { try await $0.listFolders() }
        for row in FolderChoices.rows(for: folders, account: account) {
            let mark = row.isBackedUp ? "[x]" : "[ ]"
            let role = row.role.map { "  (\($0.rawValue))" } ?? ""
            let note = row.isSelectable ? "" : "  (container only)"
            env.print("\(mark) \(row.name)\(role)\(note)")
        }
        if account.provider == .gmail {
            env.print("Gmail: All Mail holds every message once; labels are saved with each message.")
        }
    }
}
