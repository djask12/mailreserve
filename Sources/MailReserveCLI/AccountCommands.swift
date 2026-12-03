// AccountCommands.swift — `mailreserve account add | list | remove`.

import ArgumentParser
import MailReserveKit

struct Account: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Add, list or remove mail accounts.",
        subcommands: [Add.self, List.self, Remove.self]
    )

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add an account. Asks for its app password (hidden) and saves it in the Keychain.",
            discussion: "Gmail and Yahoo need an app password, not your normal password. See the README."
        )

        @Argument(help: "gmail, yahoo or imap") var provider: Provider
        @Argument(help: "The account's email address.") var email: String
        @Option(help: "IMAP server (required for imap).") var host: String?
        @Option(help: "IMAP port (TLS).") var port: Int = 993
        @Flag(help: "Save without testing the connection.") var skipTest = false
        @Flag(help: "Accept a Gmail/Yahoo password that isn't 16 lowercase letters.") var allowUnusualPassword = false

        func run() async throws {
            let env = try CLIEnvironment.current()
            let setup = env.accountSetup
            let account = try setup.newAccount(provider: provider, email: email, endpoint: host.map { ServerEndpoint(host: $0, port: port) })

            let password: String
            do {
                password = try AccountSetup.appPassword(
                    env.readPassword("App password for \(account.email) (typing is hidden): "),
                    for: provider, allowUnusual: allowUnusualPassword
                )
            } catch let error as AccountSetupError {
                // Same message as the app, plus the CLI's way out.
                let hint = if case .notAnAppPassword = error { " If you're sure, add --allow-unusual-password." } else { "" }
                throw CLIError(error.description + hint)
            }

            if !skipTest {
                env.print("Testing the connection to \(account.endpoint.host)...")
                let folders = try await setup.testConnection(account, password: password)
                env.print("Connected: \(folders.count) folders.")
            }
            let config = try setup.save(account, password: password)
            env.print("Added \(account.email). The password is saved in your Keychain.")
            if config.destination == nil {
                env.print("Next, choose where backups go: mailreserve destination set <folder>")
            }
        }
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List accounts.")

        func run() async throws {
            let env = try CLIEnvironment.current()
            let config = try env.configStore.load()
            guard !config.accounts.isEmpty else {
                env.print("No accounts yet. Add one: mailreserve account add gmail you@gmail.com")
                return
            }
            for account in config.accounts {
                let saved = (try? env.credentials.password(for: account.email)) != nil
                env.print("\(account.email)  \(account.provider.rawValue)  \(account.endpoint.host):\(account.endpoint.port)\(saved ? "" : "  (no password saved)")")
                if !account.includedFolders.isEmpty { env.print("  only: \(account.includedFolders.joined(separator: ", "))") }
                if !account.excludedFolders.isEmpty { env.print("  skipping: \(account.excludedFolders.joined(separator: ", "))") }
            }
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove an account and its saved password. Mail already backed up is kept."
        )

        @Argument(help: "The account's email address.") var email: String

        func run() async throws {
            let env = try CLIEnvironment.current()
            let (_, account) = try env.account(email)
            try env.accountSetup.remove(account.email)
            env.print("Removed \(account.email). Its backed-up mail stays in the archive.")
        }
    }
}
