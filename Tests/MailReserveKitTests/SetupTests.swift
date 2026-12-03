// SetupTests.swift — the setup services shared by the CLI and the app: adding and removing accounts,
// folder choices, preparing the destination, run history, and the config fields they rely on.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

/// A service whose login always fails, like a wrong app password.
private struct RefusingService: IMAPService {
    func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T {
        throw IMAPError.authenticationFailed("Invalid credentials (Failure)")
    }
}

/// Temp config and in-memory passwords; one fake server per account.
private final class SetupSandbox: @unchecked Sendable {
    let home = try! TemporaryDirectory()
    let credentials = InMemoryCredentialStore()
    let server = FakeMailServer()
    var refuseLogin = false

    var configStore: ConfigStore { ConfigStore(fileURL: home.url.appendingPathComponent("config.json")) }
    var setup: AccountSetup {
        AccountSetup(configStore: configStore, credentials: credentials) { _, _ in
            self.refuseLogin ? RefusingService() as any IMAPService : FakeIMAPService(server: self.server)
        }
    }
}

@Suite("AccountSetup")
struct AccountSetupTests {
    @Test("newAccount checks the address and server and refuses duplicates")
    func newAccount() throws {
        let sandbox = SetupSandbox()
        let gmail = try sandbox.setup.newAccount(provider: .gmail, email: " me@gmail.com ")
        #expect(gmail.email == "me@gmail.com" && gmail.endpoint.host == "imap.gmail.com")
        #expect(throws: ConfigError.missingServer("me@example.com")) { try sandbox.setup.newAccount(provider: .imap, email: "me@example.com") }
        #expect(throws: ConfigError.self) { try sandbox.setup.newAccount(provider: .yahoo, email: "not-an-address") }

        try sandbox.setup.save(gmail, password: "abcdefghijklmnop")
        #expect(throws: ConfigError.duplicateAccount("ME@gmail.com")) { try sandbox.setup.newAccount(provider: .gmail, email: "ME@gmail.com") }
    }

    @Test("appPassword removes spaces and checks the shape for Gmail and Yahoo")
    func appPassword() throws {
        #expect(try AccountSetup.appPassword("abcd efgh ijkl mnop\n", for: .gmail) == "abcdefghijklmnop")
        #expect(throws: AccountSetupError.noPassword) { try AccountSetup.appPassword(nil, for: .gmail) }
        #expect(throws: AccountSetupError.noPassword) { try AccountSetup.appPassword("   ", for: .imap) }
        #expect(throws: AccountSetupError.notAnAppPassword(provider: .yahoo, length: 18)) {
            try AccountSetup.appPassword("MyNormalPassword1!", for: .yahoo)
        }
        #expect(try AccountSetup.appPassword("MyNormalPassword1!", for: .yahoo, allowUnusual: true) == "MyNormalPassword1!")
        #expect(try AccountSetup.appPassword("anything", for: .imap) == "anything")
    }

    @Test("error messages are plain English and name the provider")
    func messages() {
        #expect(AccountSetupError.notAnAppPassword(provider: .gmail, length: 64).description.contains("Gmail app passwords are 16 lowercase letters (you entered 64 characters)"))
        #expect(AccountSetupError.noPassword.description == "No password entered.")
        #expect(Provider.allCases.map(\.displayName) == ["Gmail", "Yahoo", "IMAP"])
    }

    @Test("testConnection lists the folders; a refused login throws and nothing is saved")
    func testConnection() async throws {
        let sandbox = SetupSandbox()
        sandbox.server.addFolder("INBOX")
        sandbox.server.addFolder("Archive")
        let account = try sandbox.setup.newAccount(provider: .yahoo, email: "me@yahoo.com")
        #expect(try await sandbox.setup.testConnection(account, password: "abcdefghijklmnop").map(\.name) == ["INBOX", "Archive"])

        sandbox.refuseLogin = true
        await #expect(throws: IMAPError.self) { try await sandbox.setup.testConnection(account, password: "abcdefghijklmnop") }
        #expect(try sandbox.configStore.load().accounts.isEmpty)
        #expect(try sandbox.credentials.password(for: "me@yahoo.com") == nil)
    }

    @Test("save stores the password and the account; a duplicate save leaves the first password alone")
    func save() throws {
        let sandbox = SetupSandbox()
        let account = try sandbox.setup.newAccount(provider: .yahoo, email: "me@yahoo.com")
        let config = try sandbox.setup.save(account, password: "abcdefghijklmnop")
        #expect(config.account("me@yahoo.com") == account)
        #expect(try sandbox.configStore.load() == config)
        #expect(try sandbox.credentials.password(for: "me@yahoo.com") == "abcdefghijklmnop")

        #expect(throws: ConfigError.duplicateAccount("me@yahoo.com")) { try sandbox.setup.save(account, password: "zzzzzzzzzzzzzzzz") }
        #expect(try sandbox.credentials.password(for: "me@yahoo.com") == "abcdefghijklmnop")
    }

    @Test("changePassword replaces the saved password of an existing account only")
    func changePassword() throws {
        let sandbox = SetupSandbox()
        try sandbox.setup.save(try sandbox.setup.newAccount(provider: .gmail, email: "me@gmail.com"), password: "abcdefghijklmnop")
        try sandbox.setup.changePassword("ponmlkjihgfedcba", for: "ME@gmail.com")
        #expect(try sandbox.credentials.password(for: "me@gmail.com") == "ponmlkjihgfedcba")
        #expect(throws: ConfigError.unknownAccount("other@gmail.com")) { try sandbox.setup.changePassword("x", for: "other@gmail.com") }
    }

    @Test("remove deletes the account and its password; unknown accounts are refused")
    func remove() throws {
        let sandbox = SetupSandbox()
        try sandbox.setup.save(try sandbox.setup.newAccount(provider: .gmail, email: "me@gmail.com"), password: "abcdefghijklmnop")
        #expect(try sandbox.setup.remove("Me@Gmail.com").accounts.isEmpty)
        #expect(try sandbox.configStore.load().accounts.isEmpty)
        #expect(try sandbox.credentials.password(for: "me@gmail.com") == nil)
        #expect(throws: ConfigError.unknownAccount("me@gmail.com")) { try sandbox.setup.remove("me@gmail.com") }
    }
}

@Suite("FolderChoices")
struct FolderChoicesTests {
    let folders = [
        IMAPFolder(name: "INBOX"),
        IMAPFolder(name: "Bulk", attributes: ["\\Junk"]),
        IMAPFolder(name: "Unroll.me"),
        IMAPFolder(name: "Projects", attributes: ["\\Noselect"]),
        IMAPFolder(name: "Projects/2024"),
    ]

    func yahoo(include: [String] = [], exclude: [String] = []) throws -> AccountConfig {
        try AccountConfig(email: "me@yahoo.com", provider: .yahoo, includedFolders: include, excludedFolders: exclude)
    }

    func backedUp(_ account: AccountConfig) -> [String] {
        FolderChoices.rows(for: folders, account: account).filter(\.isBackedUp).map(\.name)
    }

    @Test("rows: every folder except Spam/Trash by default; Spam and containers can't be toggled")
    func defaultRows() throws {
        let rows = FolderChoices.rows(for: folders, account: try yahoo())
        #expect(rows.map(\.name) == folders.map(\.name))
        #expect(rows.filter(\.isBackedUp).map(\.name) == ["INBOX", "Unroll.me", "Projects/2024"])
        #expect(rows.filter(\.canToggle).map(\.name) == ["INBOX", "Unroll.me", "Projects/2024"])
        #expect(rows[1].role == .junk && !rows[3].isSelectable)
    }

    @Test("in include mode Spam can be switched on")
    func includeModeSpam() throws {
        let account = try yahoo(include: ["INBOX"])
        #expect(backedUp(account) == ["INBOX"])
        #expect(FolderChoices.rows(for: folders, account: account)[1].canToggle)
        #expect(backedUp(FolderChoices.setting("Bulk", backedUp: true, in: account, allFolders: folders)) == ["INBOX", "Bulk"])
    }

    @Test("Gmail: only All Mail is backed up and nothing can be toggled")
    func gmail() throws {
        let gmailFolders = [IMAPFolder(name: "INBOX"), IMAPFolder(name: "[Gmail]/All Mail", attributes: ["\\All"])]
        let account = try AccountConfig(email: "me@gmail.com", provider: .gmail)
        let rows = FolderChoices.rows(for: gmailFolders, account: account)
        #expect(rows.filter(\.isBackedUp).map(\.name) == ["[Gmail]/All Mail"])
        #expect(rows.allSatisfy { !$0.canToggle })
        #expect(FolderChoices.setting("INBOX", backedUp: true, in: account, allFolders: gmailFolders) == account)
    }

    @Test("a Gmail account without All Mail shows nothing as backed up")
    func gmailWithoutAllMail() throws {
        let account = try AccountConfig(email: "me@gmail.com", provider: .gmail)
        #expect(FolderChoices.rows(for: [IMAPFolder(name: "INBOX")], account: account).filter(\.isBackedUp).isEmpty)
    }

    @Test("exclude mode: switching off excludes, switching on un-excludes (any case)")
    func excludeToggles() throws {
        var account = FolderChoices.setting("Unroll.me", backedUp: false, in: try yahoo(), allFolders: folders)
        #expect(account.excludedFolders == ["Unroll.me"] && account.includedFolders.isEmpty)
        #expect(backedUp(account) == ["INBOX", "Projects/2024"])
        account = FolderChoices.setting("unroll.me", backedUp: true, in: account, allFolders: folders)
        #expect(account.excludedFolders.isEmpty)
    }

    @Test("include mode: switching the last folder off backs up nothing, not everything")
    func includeLastOff() throws {
        var account = FolderChoices.setting("Unroll.me", backedUp: true, in: try yahoo(include: ["INBOX"]), allFolders: folders)
        #expect(account.includedFolders == ["INBOX", "Unroll.me"])
        account = FolderChoices.setting("INBOX", backedUp: false, in: account, allFolders: folders)
        account = FolderChoices.setting("Unroll.me", backedUp: false, in: account, allFolders: folders)
        #expect(account.includedFolders.isEmpty)
        #expect(backedUp(account).isEmpty)
    }

    @Test("applying (the CLI flags): reset first, then add names without duplicates")
    func applying() throws {
        let start = try yahoo(include: ["Old"], exclude: ["Bulk"])
        let merged = FolderChoices.applying(include: [], exclude: ["Unroll.me", "unroll.me"], reset: false, to: start)
        #expect(merged.includedFolders == ["Old"] && merged.excludedFolders == ["Bulk", "Unroll.me"])
        let reset = FolderChoices.applying(include: ["INBOX"], exclude: [], reset: true, to: start)
        #expect(reset.includedFolders == ["INBOX"] && reset.excludedFolders.isEmpty)
    }
}

@Suite("DestinationSetup")
struct DestinationSetupTests {
    @Test("creates the last folder, marks it as an archive, and keeps the ID when prepared again")
    func createsAndMarks() throws {
        let home = try TemporaryDirectory()
        let folder = home.url.appendingPathComponent("MailReserve")
        let marker = try DestinationSetup.prepare(folder)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(ArchiveMarker.fileName).path))
        #expect(try DestinationSetup.prepare(folder).archiveID == marker.archiveID)
    }

    @Test("a missing parent, an unmounted volume or a file is refused, and nothing is created")
    func refusals() throws {
        let home = try TemporaryDirectory()
        let deep = home.url.appendingPathComponent("no/such/parent")
        #expect(throws: DestinationSetupError.parentMissing(deep.deletingLastPathComponent().path)) { try DestinationSetup.prepare(deep) }
        #expect(!FileManager.default.fileExists(atPath: home.url.appendingPathComponent("no").path))

        let nas = URL(fileURLWithPath: "/Volumes/MailReserveTest-\(UUID().uuidString)/Mail")
        #expect(throws: DestinationSetupError.unavailable(.missing(volumeLikelyUnmounted: true))) { try DestinationSetup.prepare(nas) }

        let file = home.url.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        #expect(throws: DestinationSetupError.unavailable(.notADirectory)) { try DestinationSetup.prepare(file) }
        #expect(DestinationSetupError.unavailable(.notADirectory).description == DestinationStatus.notADirectory.message)
        #expect(DestinationSetupError.parentMissing("/x").description == "/x doesn't exist. Check the path.")
    }
}

@Suite("RunHistory")
struct RunHistoryTests {
    @Test("no destination, a missing one, and an archive without backups")
    func emptyCases() throws {
        let home = try TemporaryDirectory()
        let support = home.url.appendingPathComponent("support")
        #expect(try RunHistory.recent(config: AppConfig(), supportDirectory: support) == .noDestination)
        let missing = AppConfig(destination: home.url.appendingPathComponent("gone").path)
        #expect(try RunHistory.recent(config: missing, supportDirectory: support) == .destinationUnavailable)

        let archive = home.url.appendingPathComponent("archive")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let config = AppConfig(destination: archive.path)
        #expect(try RunHistory.recent(config: config, supportDirectory: support) == .noBackups, "not an archive yet")
        let marker = try ArchiveMarker.openOrCreate(at: archive)
        #expect(try RunHistory.recent(config: config, supportDirectory: support) == .noBackups, "no index yet")
        #expect(!FileManager.default.fileExists(atPath: marker.indexURL(supportDirectory: support).path), "reading doesn't create an index")
        _ = try IndexStore(url: marker.indexURL(supportDirectory: support))
        #expect(try RunHistory.recent(config: config, supportDirectory: support) == .noBackups, "empty index")
    }

    @Test("runs newest first, limited, with their errors only when asked")
    func runs() throws {
        let home = try TemporaryDirectory()
        let support = home.url.appendingPathComponent("support")
        let archive = home.url.appendingPathComponent("archive")
        let marker = try DestinationSetup.prepare(archive)
        let index = try IndexStore(url: marker.indexURL(supportDirectory: support))
        let first = try index.startRun(now: Date(timeIntervalSince1970: 1_000))
        try index.finishRun(first, status: .succeeded, messagesAdded: 3, now: Date(timeIntervalSince1970: 1_100))
        let second = try index.startRun(now: Date(timeIntervalSince1970: 2_000))
        try index.recordError(runID: second, accountID: "me@yahoo.com", folder: nil, message: "No app password saved for me@yahoo.com.")
        try index.finishRun(second, status: .completedWithErrors, messagesAdded: 0, now: Date(timeIntervalSince1970: 2_100))

        let config = AppConfig(destination: archive.path)
        guard case .runs(let all) = try RunHistory.recent(config: config, supportDirectory: support) else {
            Issue.record("expected runs")
            return
        }
        #expect(all.map(\.run.status) == [.completedWithErrors, .succeeded])
        #expect(all[0].errors.map(\.message) == ["No app password saved for me@yahoo.com."])

        guard case .runs(let latest) = try RunHistory.recent(config: config, supportDirectory: support, limit: 1, includeErrors: false) else {
            Issue.record("expected runs")
            return
        }
        #expect(latest.count == 1 && latest[0].errors.isEmpty)
    }

    @Test("run statuses read as plain English")
    func statusNames() {
        #expect(RunStatus.running.displayName == "running or interrupted")
        #expect(RunStatus.succeeded.displayName == "succeeded")
        #expect(RunStatus.completedWithErrors.displayName == "finished with errors")
        #expect(RunStatus.pausedByProvider.displayName == "paused by the provider")
        #expect(RunStatus.failed.displayName == "failed")
    }
}

@Suite("AppConfig destination and updates")
struct AppConfigDestinationTests {
    @Test("a config.json from M1 (no bookmark field) still loads")
    func oldFormat() throws {
        let home = try TemporaryDirectory()
        let url = home.url.appendingPathComponent("config.json")
        try Data(#"{"version": 1, "destination": "/Volumes/Mail", "accounts": []}"#.utf8).write(to: url)
        let config = try ConfigStore(fileURL: url).load()
        #expect(config.destination == "/Volumes/Mail" && config.destinationBookmark == nil)
    }

    @Test("the bookmark is saved with its path and dropped when the path changes")
    func bookmarkFollowsPath() throws {
        let home = try TemporaryDirectory()
        let store = ConfigStore(fileURL: home.url.appendingPathComponent("config.json"))
        var config = AppConfig()
        config.setDestination("/Volumes/Mail", bookmark: Data([1, 2, 3]))
        try store.save(config)
        #expect(try store.load().destinationBookmark == Data([1, 2, 3]))

        config.setDestination("/Users/me/MailReserve")
        #expect(config.destinationBookmark == nil)
        config.setDestination(nil, bookmark: Data([4]))
        #expect(config.destination == nil && config.destinationBookmark == nil)
    }

    @Test("update replaces an account in place; unknown accounts are refused")
    func update() throws {
        var config = AppConfig()
        try config.add(AccountConfig(email: "a@yahoo.com", provider: .yahoo))
        try config.add(AccountConfig(email: "b@yahoo.com", provider: .yahoo))
        try config.update(AccountConfig(email: "A@yahoo.com", provider: .yahoo, excludedFolders: ["Bulk"]))
        #expect(config.accounts.map(\.id) == ["a@yahoo.com", "b@yahoo.com"])
        #expect(config.accounts[0].excludedFolders == ["Bulk"])
        #expect(throws: ConfigError.unknownAccount("c@yahoo.com")) { try config.update(AccountConfig(email: "c@yahoo.com", provider: .yahoo)) }
    }
}
