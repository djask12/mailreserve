// StopAndProgressTests.swift — live progress from a backup, and stopping one (the app's Stop button):
// the run ends after the current batch, records itself as stopped, leaves nothing half-written, and
// the next run finishes the job without duplicates.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("Stop and progress")
struct StopAndProgressTests {
    /// Yahoo accounts with a fake server each, a temp archive and support folder.
    final class Sandbox: @unchecked Sendable {
        let archive = try! TemporaryDirectory()
        let support = try! TemporaryDirectory()
        let credentials = InMemoryCredentialStore()
        var servers: [String: FakeMailServer] = [:]
        var config: AppConfig

        init(accounts: [String]) throws {
            config = AppConfig(destination: archive.url.path)
            for email in accounts {
                try config.add(AccountConfig(email: email, provider: .yahoo))
                try credentials.setPassword("abcdefghijklmnop", for: email)
                servers[email] = FakeMailServer()
            }
        }

        func runner(
            retry: RetryPolicy = .never,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in },
            progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }
        ) -> BackupRunner {
            let servers = self.servers
            return BackupRunner(
                config: config, credentials: credentials, supportDirectory: support.url,
                makeService: { account, _ in FakeIMAPService(server: servers[account.id]!) },
                retryPolicy: retry, sleep: sleep, progress: progress
            )
        }

        func index() throws -> IndexStore {
            try IndexStore(url: try ArchiveMarker.openOrCreate(at: archive.url).indexURL(supportDirectory: support.url))
        }
    }

    /// Cancels the task that is running the backup, from inside it (as the app's Stop button would
    /// from outside), so the test knows exactly where the stop lands.
    static func cancelCurrentTask() {
        withUnsafeCurrentTask { $0?.cancel() }
    }

    @Test("progress: connecting, each folder, then each batch of new mail")
    func progressEvents() async throws {
        let sandbox = try Sandbox(accounts: ["me@yahoo.com"])
        let server = sandbox.servers["me@yahoo.com"]!
        server.addFolder("INBOX")
        server.addFolder("Archive")
        for n in 1...150 { server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }
        let events = Recorder<BackupProgress>()

        let report = try await sandbox.runner(progress: { events.append($0) }).run()
        #expect(report.status == .succeeded)
        #expect(events.values == [
            .connecting(account: "me@yahoo.com", host: "export.imap.mail.yahoo.com"),
            .folder(account: "me@yahoo.com", name: "INBOX", position: 1, count: 2, onServer: 150),
            .downloaded(account: "me@yahoo.com", folder: "INBOX", done: 100, total: 150),
            .downloaded(account: "me@yahoo.com", folder: "INBOX", done: 150, total: 150),
            .folder(account: "me@yahoo.com", name: "Archive", position: 2, count: 2, onServer: 0),
        ])
    }

    @Test("progress reads naturally, and only folders and batches count as detail")
    func progressText() {
        #expect(BackupProgress.connecting(account: "a@x.com", host: "imap.x.com").description == "a@x.com: connecting to imap.x.com...")
        #expect(BackupProgress.folder(account: "a@x.com", name: "INBOX", position: 1, count: 3, onServer: 12).description == "a@x.com: INBOX (folder 1 of 3, 12 on the server)")
        #expect(BackupProgress.downloaded(account: "a@x.com", folder: "INBOX", done: 5, total: 9).description == "a@x.com / INBOX: 5 of 9 new messages")
        #expect(BackupProgress.retrying(account: "a@x.com", message: "waiting").description == "waiting")
        #expect(BackupProgress.folder(account: "", name: "", position: 1, count: 1, onServer: 0).isDetail)
        #expect(BackupProgress.downloaded(account: "", folder: "", done: 0, total: 0).isDetail)
        #expect(!BackupProgress.connecting(account: "", host: "").isDetail)
        #expect(!BackupProgress.retrying(account: "", message: "").isDetail)
        #expect(RunStatus.stopped.displayName == "stopped")
    }

    @Test("stopping mid-folder keeps the finished batch, skips later accounts, and the next run completes without duplicates")
    func stopMidFolder() async throws {
        let sandbox = try Sandbox(accounts: ["a@yahoo.com", "b@yahoo.com"])
        let first = sandbox.servers["a@yahoo.com"]!
        first.addFolder("INBOX")
        for n in 1...250 { first.append(FakeMailServer.message("a\(n)@x"), to: "INBOX") }
        let second = sandbox.servers["b@yahoo.com"]!
        second.addFolder("INBOX")
        for n in 1...3 { second.append(FakeMailServer.message("b\(n)@x"), to: "INBOX") }

        // Press Stop as soon as the first batch of 100 is saved. The run gets its own task, as in
        // the app, so cancelling it doesn't cancel the test.
        let stopping = sandbox.runner(progress: { event in
            if case .downloaded = event { Self.cancelCurrentTask() }
        })
        let stopped = try await Task { try await stopping.run() }.value
        #expect(stopped.status == .stopped)
        #expect(stopped.accounts.map(\.result) == [.stopped], "b@yahoo.com is left for the next run")
        #expect(stopped.accounts[0].messagesAdded == 100)
        #expect(second.downloadedUIDs.isEmpty)
        #expect(try sandbox.index().runs().first?.status == .stopped)
        #expect(try sandbox.index().errors(runID: stopped.runID).isEmpty, "stopping isn't an error")
        #expect(!FileManager.default.fileExists(atPath: sandbox.archive.url.appendingPathComponent(ArchiveLock.fileName).path), "lock released")
        #expect(!sandbox.archive.relativeContents().contains { $0.hasSuffix(".partial") })

        let resumed = try await sandbox.runner().run()
        #expect(resumed.status == .succeeded)
        #expect(resumed.accounts.map(\.messagesAdded) == [150, 3])
        #expect(first.downloadedUIDs.count == 250, "nothing downloaded twice")
        #expect(sandbox.archive.relativeContents().filter { $0.hasSuffix(".eml") }.count == 253)
    }

    @Test("stopping before the first account starts records a stopped run with no accounts")
    func stopBeforeStart() async throws {
        let sandbox = try Sandbox(accounts: ["a@yahoo.com"])
        sandbox.servers["a@yahoo.com"]!.addFolder("INBOX")
        let runner = sandbox.runner()
        let report = try await Task {
            Self.cancelCurrentTask()
            return try await runner.run()
        }.value
        #expect(report.status == .stopped)
        #expect(report.accounts.isEmpty)
    }

    @Test("stopping while waiting to retry a throttled server is a stop, not a failure")
    func stopDuringRetryWait() async throws {
        let sandbox = try Sandbox(accounts: ["a@yahoo.com"])
        let server = sandbox.servers["a@yahoo.com"]!
        server.addFolder("INBOX")
        server.throttleNextExamines = 1
        let policy = RetryPolicy(maxRetries: 3, throttleDelay: .seconds(60), networkDelay: .seconds(10), maxDelay: .seconds(900), jitter: 0)

        // Task.sleep throws CancellationError when the task is cancelled during the wait.
        let report = try await sandbox.runner(retry: policy, sleep: { _ in throw CancellationError() }).run()
        #expect(report.status == .stopped)
        #expect(report.accounts.map(\.result) == [.stopped])
        #expect(report.accounts[0].retries == 1)
        #expect(try sandbox.index().errors(runID: report.runID).isEmpty)
    }
}
