// BackupIntegrationTests.swift — a complete backup through the real IMAP client against GreenMail:
// byte-exact files in the folder tree, a second run that adds nothing, an incremental run, and a
// folder rebuilt on the server (new UIDVALIDITY) that re-links instead of re-downloading.

import Foundation
import Testing
@testable import MailReserveKit

@Suite("Backup against GreenMail", .enabled(if: IntegrationEnvironment.isEnabled))
struct BackupIntegrationTests {
    @Test("full, repeat, incremental and renumbered-folder runs")
    func backupLifecycle() async throws {
        let folder = GreenMailSeeder.uniqueFolder()
        let child = "\(folder).Q1"  // GreenMail's folder delimiter is "."
        let seeder = try GreenMailSeeder()
        try seeder.createFolder(folder)
        try seeder.createFolder(child)
        let top = (1...3).map { GreenMailSeeder.message(id: "\(folder)-top\($0)@example.com", subject: "Top \($0)") }
        let nested = (1...2).map { GreenMailSeeder.message(id: "\(folder)-q1\($0)@example.com", subject: "=?UTF-8?Q?Q1_n=C2=B0\($0)?=", extraBytes: 50_000) }
        for raw in top { try seeder.append(raw, to: folder) }
        for raw in nested { try seeder.append(raw, to: child) }

        let archive = try ScratchDirectory()
        let support = try ScratchDirectory()
        let credentials = InMemoryCredentialStore()
        let host = try IntegrationEnvironment.requireHost()
        var config = AppConfig(destination: archive.url.path)
        try config.add(AccountConfig(
            email: IntegrationEnvironment.user, provider: .imap,
            endpoint: ServerEndpoint(host: host, port: Int(IntegrationEnvironment.plainPort)),
            includedFolders: [folder, child]  // other tests share this GreenMail account
        ))
        try credentials.setPassword(IntegrationEnvironment.password, for: IntegrationEnvironment.user)
        let runner = BackupRunner(config: config, credentials: credentials, supportDirectory: support.url) { account, password in
            NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email,
                                                            password: password, tls: .plaintextForTesting))
        }

        // 1. Full backup: every message, byte-for-byte, in the folder tree.
        let first = try await runner.run()
        #expect(first.status == .succeeded)
        #expect(first.messagesAdded == 5)
        let files = archive.emlFiles()
        #expect(files.count == 5)
        #expect(files.filter { $0.contains("/\(folder)/Q1/") }.count == 2)
        #expect(files.contains { $0.contains("_Q1-n°1_") }, "encoded subject decoded into the file name")
        #expect(try Set(files.map { try archive.bytes($0) }) == Set(top + nested))

        // 2. Nothing new: nothing added.
        #expect(try await runner.run().messagesAdded == 0)

        // 3. One new message: exactly one added.
        let extra = GreenMailSeeder.message(id: "\(folder)-top4@example.com", subject: "Top 4")
        try seeder.append(extra, to: folder)
        #expect(try await runner.run().messagesAdded == 1)
        #expect(archive.emlFiles().count == 6)

        // 4. The server rebuilds Q1 (delete + recreate gives a new UIDVALIDITY): re-linked, not re-saved.
        try seeder.deleteFolder(child)
        try seeder.createFolder(child)
        for raw in nested { try seeder.append(raw, to: child) }
        let renumbered = try await runner.run()
        let q1 = try #require(renumbered.accounts.first?.report?.folders.first { $0.name == child })
        #expect(q1.uidValidityReset)
        #expect(q1.added == 0 && q1.linked == 2)
        #expect(renumbered.accounts.first?.report?.deletedOnServer == 0)
        #expect(archive.emlFiles().count == 6)

        // 5. A new Mac: the index is made again from the files, and the next backup downloads nothing.
        let marker = try ArchiveMarker.openOrCreate(at: archive.url)
        let indexURL = marker.indexURL(supportDirectory: support.url)
        try FileManager.default.removeItem(at: indexURL)
        let rebuilt = try await IndexRebuilder(config: config, supportDirectory: support.url).run()
        #expect(rebuilt == RebuildReport(messages: 6))
        let afterwards = try await runner.run()
        #expect(afterwards.status == .succeeded && afterwards.messagesAdded == 0)
        #expect(afterwards.accounts.first?.report?.linked == 6)
        #expect(afterwards.accounts.first?.report?.deletedOnServer == 0)
        #expect(archive.emlFiles().count == 6)
        let folders = try IndexStore(url: indexURL).totals().folders.filter { $0.messages > 0 }
        #expect(Dictionary(uniqueKeysWithValues: folders.map { ($0.name, $0.messages) }) == [folder: 4, child: 2])
    }
}

@Suite("Stopping a backup against GreenMail", .enabled(if: IntegrationEnvironment.isEnabled))
struct StopIntegrationTests {
    @Test("stopped after the first batch: the connection closes cleanly and the next run finishes without duplicates")
    func stopThenResume() async throws {
        let folder = GreenMailSeeder.uniqueFolder()
        let seeder = try GreenMailSeeder()
        try seeder.createFolder(folder)
        try seeder.appendMany(count: 250, to: folder) { n in
            (GreenMailSeeder.message(id: "\(folder)-\(n)@example.com", subject: "Message \(n)"), "02-Jan-2025 14:03:09 -0800")
        }

        let archive = try ScratchDirectory()
        let support = try ScratchDirectory()
        let credentials = InMemoryCredentialStore()
        let host = try IntegrationEnvironment.requireHost()
        var config = AppConfig(destination: archive.url.path)
        try config.add(AccountConfig(
            email: IntegrationEnvironment.user, provider: .imap,
            endpoint: ServerEndpoint(host: host, port: Int(IntegrationEnvironment.plainPort)),
            includedFolders: [folder]
        ))
        try credentials.setPassword(IntegrationEnvironment.password, for: IntegrationEnvironment.user)
        func runner(progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }) -> BackupRunner {
            BackupRunner(config: config, credentials: credentials, supportDirectory: support.url, makeService: { account, password in
                NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email,
                                                                password: password, tls: .plaintextForTesting))
            }, progress: progress)
        }

        // Stop once the first batch (100) is saved. The run has its own task, as in the app.
        let stopping = runner { event in
            if case .downloaded = event { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let stopped = try await Task { try await stopping.run() }.value
        #expect(stopped.status == .stopped)
        #expect(stopped.messagesAdded == 100)
        #expect(archive.emlFiles().count == 100)

        let resumed = try await runner().run()
        #expect(resumed.status == .succeeded)
        #expect(resumed.messagesAdded == 150)
        #expect(Set(archive.emlFiles()).count == 250)
    }
}

/// A temporary folder for one test, removed afterwards.
final class ScratchDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("MailReserveIT-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// .eml files, relative to the folder.
    func emlFiles() -> [String] {
        let base = url.standardizedFileURL.path + "/"
        let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.standardizedFileURL.path } ?? []
        return all.filter { $0.hasSuffix(".eml") }.map { $0.hasPrefix(base) ? String($0.dropFirst(base.count)) : $0 }
    }

    func bytes(_ relativePath: String) throws -> [UInt8] {
        Array(try Data(contentsOf: url.appendingPathComponent(relativePath)))
    }
}
