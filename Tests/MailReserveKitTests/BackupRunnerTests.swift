// BackupRunnerTests.swift — a whole backup run: destination checks, where the index lives, the run
// log, and what happens when an account has no password or the provider throttles.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("BackupRunner")
struct BackupRunnerTests {
    struct Setup {
        let archive: TemporaryDirectory
        let support: TemporaryDirectory
        let credentials = InMemoryCredentialStore()
        var servers: [String: FakeMailServer] = [:]
        var config: AppConfig

        init(accounts: [String] = ["me@yahoo.com"]) throws {
            archive = try TemporaryDirectory()
            support = try TemporaryDirectory()
            config = AppConfig(destination: archive.url.path)
            for email in accounts {
                try config.add(AccountConfig(email: email, provider: .yahoo))
                try credentials.setPassword("abcdefghijklmnop", for: email)
                let server = FakeMailServer()
                server.addFolder("INBOX")
                servers[email] = server
            }
        }

        func runner() -> BackupRunner {
            let servers = self.servers
            return BackupRunner(config: config, credentials: credentials, supportDirectory: support.url) { account, password in
                precondition(password == "abcdefghijklmnop")
                return FakeIMAPService(server: servers[account.id]!)
            }
        }

        func index() throws -> IndexStore {
            let marker = try ArchiveMarker.openOrCreate(at: archive.url)
            return try IndexStore(url: marker.indexURL(supportDirectory: support.url))
        }
    }

    @Test("a run archives mail, keeps the index on the Mac, writes a log, and records itself")
    func happyPath() async throws {
        let setup = try Setup()
        for n in 1...3 { setup.servers["me@yahoo.com"]!.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }

        let report = try await setup.runner().run()
        #expect(report.status == .succeeded)
        #expect(report.messagesAdded == 3)
        #expect(report.accounts.map(\.result) == [.synced])

        let contents = setup.archive.relativeContents()
        #expect(contents.contains(ArchiveMarker.fileName))
        #expect(!contents.contains { $0.hasSuffix(".sqlite") }, "the index must not be on the destination (it may be a NAS)")
        #expect(setup.support.relativeContents().contains { $0.hasSuffix("index.sqlite") })

        let log = try #require(report.logFile)
        #expect(log.path.hasPrefix(setup.archive.url.appendingPathComponent("logs").path))
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("Backup started") && text.contains("3 new") && text.contains("Backup finished: succeeded"))
        #expect(!text.contains("abcdefghijklmnop"), "never log passwords")

        let runs = try setup.index().runs()
        #expect(runs.first?.status == .succeeded && runs.first?.messagesAdded == 3)

        let second = try await setup.runner().run()
        #expect(second.messagesAdded == 0)
    }

    @Test("no destination, a missing one, or an unmounted NAS stops the run before anything is written")
    func destinations() async throws {
        var setup = try Setup()
        setup.config.destination = nil
        await #expect(throws: BackupError.noDestination) { try await setup.runner().run() }

        setup.config.destination = "/Volumes/MailReserveTest-\(UUID().uuidString)/Mail"
        await #expect(throws: BackupError.destinationUnavailable(.missing(volumeLikelyUnmounted: true))) {
            try await setup.runner().run()
        }
    }

    @Test("no accounts, or an unknown one, is an error")
    func accounts() async throws {
        var setup = try Setup()
        await #expect(throws: BackupError.unknownAccount("other@yahoo.com")) { try await setup.runner().run(only: ["other@yahoo.com"]) }
        setup.config.accounts = []
        await #expect(throws: BackupError.noAccounts) { try await setup.runner().run() }
    }

    @Test("an account without a saved password fails on its own; the others still back up")
    func missingPassword() async throws {
        let setup = try Setup(accounts: ["one@yahoo.com", "two@yahoo.com"])
        try setup.credentials.removePassword(for: "one@yahoo.com")
        setup.servers["two@yahoo.com"]!.append(FakeMailServer.message("x@x"), to: "INBOX")

        let report = try await setup.runner().run()
        #expect(report.status == .completedWithErrors)
        #expect(report.accounts[0].result == .failed("No app password saved for one@yahoo.com."))
        #expect(report.accounts[1].result == .synced)
        #expect(report.messagesAdded == 1)
        #expect(try setup.index().errors(runID: report.runID).count == 1)
    }

    @Test("provider throttling pauses the run instead of failing it")
    func throttled() async throws {
        let setup = try Setup()
        setup.servers["me@yahoo.com"]!.throttleExamine = true
        let report = try await setup.runner().run()
        #expect(report.status == .pausedByProvider)
        guard case .pausedByProvider = report.accounts[0].result else {
            Issue.record("expected pausedByProvider, got \(report.accounts[0].result)")
            return
        }
    }

    @Test("other failures (like a lost connection) are recorded per account")
    func otherFailure() async throws {
        let setup = try Setup()
        let server = setup.servers["me@yahoo.com"]!
        server.append(FakeMailServer.message("a@x"), to: "INBOX")
        server.dropConnectionAfterBodies = 0
        let report = try await setup.runner().run()
        #expect(report.status == .completedWithErrors)
        guard case .failed(let message) = report.accounts[0].result else {
            Issue.record("expected failed, got \(report.accounts[0].result)")
            return
        }
        #expect(message.contains("closed the connection"))
    }

    @Test("only the named accounts run")
    func only() async throws {
        let setup = try Setup(accounts: ["one@yahoo.com", "two@yahoo.com"])
        let report = try await setup.runner().run(only: ["TWO@yahoo.com"])
        #expect(report.accounts.map(\.email) == ["two@yahoo.com"])
    }

    @Test("an in-memory log keeps its lines without a file")
    func memoryLog() {
        let log = RunLog(directory: nil)
        log.write("hello", at: Date(timeIntervalSince1970: 0))
        #expect(log.fileURL == nil)
        #expect(log.lines == ["1970-01-01T00:00:00Z hello"])
    }

    @Test("backup errors read well", arguments: [
        BackupError.noDestination, .noAccounts, .unknownAccount("x"), .destinationUnavailable(.notWritable),
    ])
    func descriptions(_ error: BackupError) {
        #expect(!error.description.isEmpty)
    }
}
