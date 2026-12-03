// CLIEnvironment.swift — everything a command touches outside itself: the config file, the
// password store, the IMAP connection, the terminal. The real one uses the Keychain and real
// servers; tests swap in fakes with `CLIEnvironment.$override.withValue(...)`.

import Foundation
import MailReserveKit
#if canImport(Glibc)
import Glibc
#endif

public struct CLIEnvironment: Sendable {
    public var configStore: ConfigStore
    public var credentials: any CredentialStore
    /// Where local indexes live (~/Library/Application Support/MailReserve).
    public var supportDirectory: URL
    public var makeService: BackupRunner.ServiceFactory
    /// How patiently backups retry throttling and dropped connections.
    public var retryPolicy: RetryPolicy
    /// Waits between retries (tests return at once).
    public var sleep: @Sendable (Duration) async throws -> Void
    /// Asks for a secret without echoing it; nil when nothing was entered.
    public var readPassword: @Sendable (_ prompt: String) -> String?
    public var print: @Sendable (_ line: String) -> Void

    public init(
        configStore: ConfigStore, credentials: any CredentialStore, supportDirectory: URL,
        makeService: @escaping BackupRunner.ServiceFactory,
        retryPolicy: RetryPolicy = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        readPassword: @escaping @Sendable (String) -> String?, print: @escaping @Sendable (String) -> Void
    ) {
        self.configStore = configStore
        self.credentials = credentials
        self.supportDirectory = supportDirectory
        self.makeService = makeService
        self.retryPolicy = retryPolicy
        self.sleep = sleep
        self.readPassword = readPassword
        self.print = print
    }

    /// Set by tests to replace the real environment for the commands they run.
    @TaskLocal public static var override: CLIEnvironment?

    static func current() throws -> CLIEnvironment {
        if let override { return override }
        return CLIEnvironment(
            configStore: try ConfigStore.defaultStore(),
            credentials: Self.systemCredentials(),
            supportDirectory: try SupportDirectory.url(),
            makeService: { account, password in
                NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email, password: password))
            },
            readPassword: { prompt in SecretPrompt.read(prompt) },
            print: { Swift.print($0) }
        )
    }

    private static func systemCredentials() -> any CredentialStore {
        #if canImport(Security)
        return KeychainCredentialStore()
        #else
        return UnavailableCredentialStore()
        #endif
    }

    /// The saved app password for `account`, or a message saying how to add one.
    func password(for account: AccountConfig) throws -> String {
        guard let password = try credentials.password(for: account.email) else {
            throw CLIError("No app password is saved for \(account.email). Remove and re-add the account: mailreserve account remove \(account.email)")
        }
        return password
    }

    /// Adding and removing accounts, with this environment's config, passwords and servers.
    var accountSetup: AccountSetup {
        AccountSetup(configStore: configStore, credentials: credentials, makeService: makeService)
    }

    func account(_ email: String) throws -> (AppConfig, AccountConfig) {
        let config = try configStore.load()
        guard let account = config.account(email) else {
            throw CLIError("No account named \(email). See: mailreserve account list")
        }
        return (config, account)
    }
}

/// A message shown to the user as "Error: ...".
public struct CLIError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Linux builds (CI) have no Keychain; commands that need a password say so.
struct UnavailableCredentialStore: CredentialStore {
    func password(for email: String) throws -> String? { throw CLIError("Saving passwords needs the macOS Keychain.") }
    func setPassword(_ password: String, for email: String) throws { throw CLIError("Saving passwords needs the macOS Keychain.") }
    func removePassword(for email: String) throws {}
}

/// Reads a password from the terminal with echo turned off.
enum SecretPrompt {
    static func read(_ prompt: String) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 512)
        guard let result = readpassphrase(prompt, &buffer, buffer.count, 0) else { return nil }
        let value = String(cString: result)
        #else
        guard let result = getpass(prompt) else { return nil }
        let value = String(cString: result)
        #endif
        return value.isEmpty ? nil : value
    }
}

/// "2.4 MB", "830 KB", "12 bytes".
func formatBytes(_ count: Int) -> String {
    switch count {
    case ..<1_024: return "\(count) bytes"
    case ..<1_048_576: return "\(count / 1_024) KB"
    case ..<1_073_741_824: return String(format: "%.1f MB", Double(count) / 1_048_576)
    default: return String(format: "%.2f GB", Double(count) / 1_073_741_824)
    }
}
