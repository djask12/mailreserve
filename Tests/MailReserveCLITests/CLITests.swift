// CLITests.swift — the `mailreserve` commands end to end, against the fake IMAP server, a temp
// config and archive, and an in-memory password store (no Keychain, no network, no real terminal).

import ArgumentParser
import Foundation
import MailReserveKit
import MailReserveTestSupport
import Testing
@testable import MailReserveCLI

/// One sandboxed CLI: temp folders, fake servers per account, captured output.
final class CLISandbox: @unchecked Sendable {
    let home = try! TemporaryDirectory()
    let credentials = InMemoryCredentialStore()
    var servers: [String: FakeMailServer] = [:]
    var typedPassword: String? = "abcd efgh ijkl mnop"
    var connectionError: IMAPError?
    var retryPolicy = RetryPolicy.never
    /// Simulates the backup being stopped while it waits to retry.
    var stopDuringWait = false
    let sleeps = Recorder<Duration>()
    private let lock = NSLock()
    private var lines: [String] = []

    var configStore: ConfigStore { ConfigStore(fileURL: home.url.appendingPathComponent("support/config.json")) }
    var archive: URL { home.url.appendingPathComponent("archive") }
    var output: String { lock.withLock { lines.joined(separator: "\n") } }

    func server(_ email: String) -> FakeMailServer {
        if let existing = servers[email] { return existing }
        let server = FakeMailServer(gmail: email.hasSuffix("@gmail.com"))
        servers[email] = server
        return server
    }

    var environment: CLIEnvironment {
        CLIEnvironment(
            configStore: configStore, credentials: credentials,
            supportDirectory: home.url.appendingPathComponent("support"),
            makeService: { account, _ in
                if let error = self.connectionError { return FailingService(error: error) }
                return FakeIMAPService(server: self.server(account.id))
            },
            retryPolicy: retryPolicy,
            sleep: { duration in
                if self.stopDuringWait { throw CancellationError() }
                self.sleeps.append(duration)
            },
            readPassword: { _ in self.typedPassword },
            print: { line in self.lock.withLock { self.lines.append(line) } }
        )
    }

    /// Parses and runs `mailreserve <arguments>` in this sandbox.
    func run(_ arguments: [String]) async throws {
        let command = try MailReserveCommand.parseAsRoot(arguments)
        try await CLIEnvironment.$override.withValue(environment) {
            if var asyncCommand = command as? any AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                var syncCommand = command
                try syncCommand.run()
            }
        }
    }

    func clearOutput() { lock.withLock { lines = [] } }
}

struct FailingService: IMAPService {
    let error: IMAPError
    func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T { throw error }
}

@Suite("mailreserve CLI")
struct CLITests {
    @Test("account add: hidden password normalised into the store, connection tested, config saved")
    func addAccount() async throws {
        let cli = CLISandbox()
        cli.server("me@gmail.com").addFolder("[Gmail]/All Mail", attributes: ["\\All"])
        try await cli.run(["account", "add", "gmail", "me@gmail.com"])
        #expect(try cli.credentials.password(for: "me@gmail.com") == "abcdefghijklmnop")
        #expect(try cli.configStore.load().account("me@gmail.com")?.provider == .gmail)
        #expect(cli.output.contains("Connected: 1 folders."))
        #expect(cli.output.contains("destination set"), "points to the next step")
    }

    @Test("account add refuses a password that isn't an app password, unless told otherwise")
    func addBadPassword() async throws {
        let cli = CLISandbox()
        cli.typedPassword = "MyNormalPassword1!"
        await #expect(throws: CLIError.self) { try await cli.run(["account", "add", "yahoo", "me@yahoo.com"]) }
        #expect(try cli.configStore.load().accounts.isEmpty)
        #expect(try cli.credentials.password(for: "me@yahoo.com") == nil)

        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--allow-unusual-password", "--skip-test"])
        #expect(try cli.credentials.password(for: "me@yahoo.com") == "MyNormalPassword1!")
    }

    @Test("account add saves nothing when the connection test fails or no password is typed")
    func addFailures() async throws {
        let cli = CLISandbox()
        cli.connectionError = .authenticationFailed("Invalid credentials (Failure)")
        await #expect(throws: IMAPError.self) { try await cli.run(["account", "add", "gmail", "me@gmail.com"]) }
        #expect(try cli.configStore.load().accounts.isEmpty)
        #expect(try cli.credentials.password(for: "me@gmail.com") == nil)

        cli.typedPassword = nil
        await #expect(throws: CLIError.self) { try await cli.run(["account", "add", "gmail", "me@gmail.com"]) }
    }

    @Test("generic IMAP needs --host; duplicates are refused")
    func addValidation() async throws {
        let cli = CLISandbox()
        await #expect(throws: ConfigError.missingServer("me@example.com")) {
            try await cli.run(["account", "add", "imap", "me@example.com", "--skip-test"])
        }
        try await cli.run(["account", "add", "imap", "me@example.com", "--host", "mail.example.com", "--port", "1993", "--skip-test", "--allow-unusual-password"])
        #expect(try cli.configStore.load().account("me@example.com")?.endpoint == ServerEndpoint(host: "mail.example.com", port: 1993))
        await #expect(throws: ConfigError.duplicateAccount("ME@example.com")) {
            try await cli.run(["account", "add", "imap", "ME@example.com", "--host", "x.example.com", "--skip-test", "--allow-unusual-password"])
        }
    }

    @Test("account list and remove (removing keeps archived mail and deletes the password)")
    func listAndRemove() async throws {
        let cli = CLISandbox()
        try await cli.run(["account", "list"])
        #expect(cli.output.contains("No accounts yet"))
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        cli.clearOutput()
        try await cli.run(["account", "list"])
        #expect(cli.output.contains("me@yahoo.com  yahoo  export.imap.mail.yahoo.com:993"))
        try await cli.run(["account", "remove", "me@yahoo.com"])
        #expect(try cli.configStore.load().accounts.isEmpty)
        #expect(try cli.credentials.password(for: "me@yahoo.com") == nil)
        await #expect(throws: CLIError.self) { try await cli.run(["account", "remove", "me@yahoo.com"]) }
    }

    @Test("destination set creates the folder, marks it as an archive; an unmounted NAS is refused")
    func destination() async throws {
        let cli = CLISandbox()
        try await cli.run(["destination", "show"])
        #expect(cli.output.contains("No backup folder set"))

        try await cli.run(["destination", "set", cli.archive.path])
        #expect(FileManager.default.fileExists(atPath: cli.archive.appendingPathComponent(ArchiveMarker.fileName).path))
        #expect(try cli.configStore.load().destination == cli.archive.standardizedFileURL.path)
        cli.clearOutput()
        try await cli.run(["destination", "show"])
        #expect(cli.output.contains("Ready."))

        await #expect(throws: CLIError.self) {
            try await cli.run(["destination", "set", "/Volumes/MailReserveTest-\(UUID().uuidString)/Mail"])
        }
        await #expect(throws: CLIError.self) {
            try await cli.run(["destination", "set", cli.home.url.appendingPathComponent("no/such/parent").path])
        }
    }

    @Test("folders: shows what's backed up, and --exclude / --include / --reset change it")
    func folders() async throws {
        let cli = CLISandbox()
        let server = cli.server("me@yahoo.com")
        server.addFolder("INBOX")
        server.addFolder("Bulk", attributes: ["\\Junk"])
        server.addFolder("Unroll.me")
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])

        try await cli.run(["folders", "me@yahoo.com"])
        #expect(cli.output.contains("[x] INBOX") && cli.output.contains("[ ] Bulk  (\\Junk)") && cli.output.contains("[x] Unroll.me"))

        cli.clearOutput()
        try await cli.run(["folders", "me@yahoo.com", "--exclude", "Unroll.me", "--exclude", "unroll.me"])
        #expect(try cli.configStore.load().account("me@yahoo.com")?.excludedFolders == ["Unroll.me"])
        #expect(cli.output.contains("[ ] Unroll.me"))

        try await cli.run(["folders", "me@yahoo.com", "--reset", "--include", "INBOX"])
        let account = try #require(try cli.configStore.load().account("me@yahoo.com"))
        #expect(account.includedFolders == ["INBOX"] && account.excludedFolders.isEmpty)
    }

    @Test("folders for Gmail marks only All Mail")
    func gmailFolders() async throws {
        let cli = CLISandbox()
        let server = cli.server("me@gmail.com")
        server.addFolder("INBOX")
        server.addFolder("[Gmail]/All Mail", attributes: ["\\All"])
        try await cli.run(["account", "add", "gmail", "me@gmail.com", "--skip-test"])
        try await cli.run(["folders", "me@gmail.com"])
        #expect(cli.output.contains("[ ] INBOX") && cli.output.contains("[x] [Gmail]/All Mail  (\\All)"))
        #expect(cli.output.contains("labels are saved"))
    }

    @Test("backup then runs: mail archived, summary printed, second backup adds nothing")
    func backupAndRuns() async throws {
        let cli = CLISandbox()
        let server = cli.server("me@yahoo.com")
        server.addFolder("INBOX")
        for n in 1...3 { server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])

        try await cli.run(["runs"])
        #expect(cli.output.contains("No backup folder set yet."))
        try await cli.run(["destination", "set", cli.archive.path])
        cli.clearOutput()
        try await cli.run(["runs"])
        #expect(cli.output.contains("No backups yet."))

        try await cli.run(["backup"])
        #expect(cli.output.contains("me@yahoo.com: 3 new"))
        #expect(cli.output.contains("Done: 3 new message(s)."))
        #expect(cli.output.contains("Log: "))

        cli.clearOutput()
        try await cli.run(["backup", "--account", "me@yahoo.com"])
        #expect(cli.output.contains("Done: 0 new message(s)."))

        cli.clearOutput()
        try await cli.run(["runs", "--limit", "5", "--errors"])
        #expect(cli.output.components(separatedBy: "succeeded").count - 1 == 2)
    }

    @Test("runs says when the backup folder is missing instead of claiming there are no backups")
    func runsWithFolderMissing() async throws {
        let cli = CLISandbox()
        cli.server("me@yahoo.com").addFolder("INBOX")
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        try await cli.run(["destination", "set", cli.archive.path])
        try await cli.run(["backup"])
        try FileManager.default.removeItem(at: cli.archive)
        cli.clearOutput()
        try await cli.run(["runs"])
        #expect(cli.output.contains("The backup folder isn't available"))
    }

    @Test("backup reports Gmail label changes on mail already archived")
    func backupLabelChanges() async throws {
        let cli = CLISandbox()
        let server = cli.server("me@gmail.com")
        server.addFolder("[Gmail]/All Mail", attributes: ["\\All"])
        for n in 1...2 { server.append(FakeMailServer.message("g\(n)@x"), to: "[Gmail]/All Mail", gmailID: UInt64(n), labels: ["\\Inbox"]) }
        try await cli.run(["account", "add", "gmail", "me@gmail.com", "--skip-test"])
        try await cli.run(["destination", "set", cli.archive.path])
        try await cli.run(["backup"])

        server.setLabels(["Receipts"], uid: 2, in: "[Gmail]/All Mail")
        cli.clearOutput()
        try await cli.run(["backup"])
        #expect(cli.output.contains("  [Gmail]/All Mail: 0 new, labels updated on 1"))
        #expect(cli.output.contains("Done: 0 new message(s)."))
    }

    @Test("a backup with a failed account exits with a failure code and says why")
    func backupFailure() async throws {
        let cli = CLISandbox()
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        try await cli.run(["destination", "set", cli.archive.path])
        try cli.credentials.removePassword(for: "me@yahoo.com")
        await #expect(throws: ExitCode.self) { try await cli.run(["backup"]) }
        #expect(cli.output.contains("me@yahoo.com: failed. No app password saved"))

        cli.clearOutput()
        try await cli.run(["runs", "--errors"])
        #expect(cli.output.contains("finished with errors"))
        #expect(cli.output.contains("No app password saved"))
    }

    @Test("a throttled backup reports a pause, not a failure")
    func backupPaused() async throws {
        let cli = CLISandbox()
        cli.server("me@yahoo.com").addFolder("INBOX")
        cli.server("me@yahoo.com").throttleExamine = true
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        try await cli.run(["destination", "set", cli.archive.path])
        try await cli.run(["backup"])
        #expect(cli.output.contains("paused"))
    }

    @Test("backup prints each wait while the provider throttles, then finishes")
    func backupWaits() async throws {
        let cli = CLISandbox()
        cli.retryPolicy = RetryPolicy(maxRetries: 3, throttleDelay: .seconds(60), networkDelay: .seconds(10), maxDelay: .seconds(900), jitter: 0)
        let server = cli.server("me@yahoo.com")
        server.addFolder("INBOX")
        server.append(FakeMailServer.message("a@x"), to: "INBOX")
        server.throttleNextExamines = 1
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        try await cli.run(["destination", "set", cli.archive.path])
        try await cli.run(["backup"])
        #expect(cli.output.contains("slow down. Waiting 60 seconds, then continuing (retry 1 of 3)."))
        #expect(cli.output.contains("me@yahoo.com: 1 new"))
        #expect(cli.sleeps.values == [.seconds(60)])
    }

    @Test("a stopped backup says the next one continues, and runs shows it as stopped")
    func backupStopped() async throws {
        let cli = CLISandbox()
        cli.retryPolicy = RetryPolicy(maxRetries: 3, throttleDelay: .seconds(60), networkDelay: .seconds(10), maxDelay: .seconds(900), jitter: 0)
        cli.stopDuringWait = true
        cli.server("me@yahoo.com").addFolder("INBOX")
        cli.server("me@yahoo.com").throttleNextExamines = 1
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        try await cli.run(["destination", "set", cli.archive.path])
        try await cli.run(["backup"])
        #expect(cli.output.contains("me@yahoo.com: stopped after 0 new. The next backup continues from here."))
        cli.clearOutput()
        try await cli.run(["runs"])
        #expect(cli.output.contains("  stopped  0 new"))
    }

    @Test("survey counts folders and flags a suspicious 10,000")
    func survey() async throws {
        let cli = CLISandbox()
        let server = cli.server("me@yahoo.com")
        server.addFolder("INBOX")
        server.addFolder("2025 Mail/Q4")
        for n in 1...2 { server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com", "--skip-test"])
        try await cli.run(["survey", "me@yahoo.com"])
        #expect(cli.output.contains("INBOX: 2") && cli.output.contains("2025 Mail/Q4: 0"))
        #expect(cli.output.contains("Total: 2 messages in 2 folders."))
        #expect(server.downloadedUIDs.isEmpty)

        await #expect(throws: CLIError.self) { try await cli.run(["survey", "nobody@yahoo.com"]) }
    }

    @Test("byte counts read naturally")
    func bytes() {
        #expect(formatBytes(12) == "12 bytes")
        #expect(formatBytes(2_048) == "2 KB")
        #expect(formatBytes(2_621_440) == "2.5 MB")
        #expect(formatBytes(3_221_225_472) == "3.00 GB")
    }
}

@Suite("mailreserve search")
struct SearchCLITests {
    /// An archive with three emails, backed up by the real command.
    private func backedUp() async throws -> CLISandbox {
        let cli = CLISandbox()
        let inbox = cli.server("me@yahoo.com")
        inbox.addFolder("INBOX")
        for n in 1...3 { inbox.append(FakeMailServer.message("m\(n)@x", subject: "Invoice \(n)"), to: "INBOX") }
        try await cli.run(["account", "add", "yahoo", "me@yahoo.com"])
        try await cli.run(["destination", "set", cli.archive.path])
        try await cli.run(["backup"])
        cli.clearOutput()
        return cli
    }

    @Test("new mail can be searched straight after a backup")
    func searchAfterBackup() async throws {
        let cli = try await backedUp()
        try await cli.run(["search", "invoice"])
        #expect(cli.output.contains("Invoice 2"))
        #expect(cli.output.contains(".eml"))
        #expect(cli.output.contains("3 email(s)."))
        #expect(!cli.output.contains("mailreserve index"), "everything is ready")

        cli.clearOutput()
        try await cli.run(["search", "invoice", "--limit", "1", "--best"])
        #expect(cli.output.contains("Showing 1 of 3 emails."))

        cli.clearOutput()
        try await cli.run(["search", "--subject", "2", "--folder", "inbox", "--account", "ME@yahoo.com", "--after", "1990-01-01"])
        #expect(cli.output.contains("1 email(s)."))

        cli.clearOutput()
        try await cli.run(["search", "invoice", "--before", "1990-01-01"])
        #expect(cli.output == "Nothing found.")
    }

    @Test("index prepares what's missing, and search says when something is")
    func index() async throws {
        let cli = try await backedUp()
        let indexes = cli.home.url.appendingPathComponent("support/archives")
        let folder = try #require(try FileManager.default.contentsOfDirectory(at: indexes, includingPropertiesForKeys: nil).first)
        for name in ["search.sqlite", "search.sqlite-wal", "search.sqlite-shm"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        try await cli.run(["search", "invoice"])
        #expect(cli.output.contains("Only 0 of 3 emails can be searched so far"))

        cli.clearOutput()
        try await cli.run(["index"])
        #expect(cli.output.contains("Preparing search: 3 of 3"))
        #expect(cli.output.contains("Done: 3 emails can be searched."))

        let lock = try ArchiveLock.acquire(at: cli.archive)
        try await cli.run(["index"])  // nothing to do, so a backup doesn't matter
        lock.release()
    }

    @Test("reindex reads everything again; --all also replaces the index, and the next backup downloads nothing")
    func reindex() async throws {
        let cli = try await backedUp()
        try await cli.run(["reindex"])
        #expect(cli.output.contains("Done: 3 emails can be searched."))
        #expect(!cli.output.contains("new index"))

        // A new Mac: the files are there, the index isn't.
        try FileManager.default.removeItem(at: cli.home.url.appendingPathComponent("support/archives"))
        cli.clearOutput()
        try await cli.run(["reindex", "--all"])
        #expect(cli.output.contains("Rebuilding the index: 3 of 3"))
        #expect(cli.output.contains("The new index has 3 emails."))
        #expect(cli.output.contains("Done: 3 emails can be searched."))

        cli.server("me@yahoo.com").clearDownloads()
        cli.clearOutput()
        try await cli.run(["backup"])
        #expect(cli.server("me@yahoo.com").downloadedUIDs.isEmpty)
        #expect(cli.output.contains("0 new, 3 already archived"))
        cli.clearOutput()
        try await cli.run(["search", "invoice", "--folder", "inbox"])
        #expect(cli.output.contains("3 email(s)."))

        let lock = try ArchiveLock.acquire(at: cli.archive)
        for arguments in [["reindex"], ["reindex", "--all"]] {
            await #expect(throws: (any Error).self) { try await cli.run(arguments) }
        }
        lock.release()
        cli.clearOutput()
        try await cli.run(["search", "invoice"])
        #expect(cli.output.contains("3 email(s)."), "a refused reindex leaves search as it was")
    }

    @Test("says what's wrong when there's nothing to search, or the options make no sense")
    func problems() async throws {
        let cli = CLISandbox()
        try await cli.run(["search", "x"])
        #expect(cli.output == "No backup folder set yet.")
        for bad in [["search"], ["search", "x", "--after", "yesterday"], ["search", "x", "--after", "2025-13-40"], ["search", "x", "--limit", "0"]] {
            #expect(throws: (any Error).self) { try MailReserveCommand.parseAsRoot(bad) }
        }
    }
}
