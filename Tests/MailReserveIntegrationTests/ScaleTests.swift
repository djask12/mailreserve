// ScaleTests.swift — the "100k+ messages per account" promise, checked against GreenMail: back up
// MAILRESERVE_SCALE_MESSAGES messages (100,000 in the nightly workflow) in one account, keep the
// process's peak memory under a fixed budget (it must not grow with the mailbox), and add nothing on
// a re-run.
//
// The messages are spread over folders of MAILRESERVE_SCALE_FOLDER_SIZE (default 2,000). GreenMail,
// not MailReserve, is the limit there: its per-command work grows with folder size, so one
// 100k-message folder takes it hours while MailReserve sits idle waiting for replies.
//
// Off unless MAILRESERVE_SCALE_MESSAGES is set: it takes many minutes, so it runs in
// .github/workflows/nightly.yml, not on every PR. Locally:
//   MAILRESERVE_SCALE_MESSAGES=10000 scripts/test-integration.sh Scale

import Foundation
import Testing
import MailReserveKit

enum ScaleEnvironment {
    private static let env = ProcessInfo.processInfo.environment

    static var messageCount: Int? { env["MAILRESERVE_SCALE_MESSAGES"].flatMap(Int.init) }

    static var folderSize: Int { env["MAILRESERVE_SCALE_FOLDER_SIZE"].flatMap(Int.init) ?? 2_000 }

    /// Peak memory allowed for the whole test process, in MB. Holding the mailbox in memory would
    /// blow far past this at 100k messages; streaming stays well under it.
    static var memoryBudgetMB: Int { env["MAILRESERVE_SCALE_MEMORY_MB"].flatMap(Int.init) ?? 300 }
}

@Suite("Scale", .enabled(if: ScaleEnvironment.messageCount != nil))
struct ScaleTests {
    @Test("a big account backs up in bounded memory, and a re-run adds nothing")
    func bigAccount() async throws {
        let count = try #require(ScaleEnvironment.messageCount)
        let folders = try Self.seed(count: count, folderSize: ScaleEnvironment.folderSize)

        let archive = try ScratchDirectory()
        let support = try ScratchDirectory()
        let runner = try Self.runner(archive: archive, support: support, folders: folders)

        let start = Date()
        let first = try await runner.run()
        let peakMB = Self.peakMemoryMB()
        print("scale: first run added \(first.messagesAdded) from \(folders.count) folders in \(Self.seconds(since: start)); peak memory \(peakMB) MB (budget \(ScaleEnvironment.memoryBudgetMB) MB)")

        #expect(first.status == .succeeded)
        #expect(first.messagesAdded == count)
        #expect(archive.emlFiles().count == count)
        #expect(peakMB <= ScaleEnvironment.memoryBudgetMB, "peak memory \(peakMB) MB is over the \(ScaleEnvironment.memoryBudgetMB) MB budget")

        let again = Date()
        let second = try await runner.run()
        print("scale: second run added \(second.messagesAdded) in \(Self.seconds(since: again))")
        #expect(second.status == .succeeded)
        #expect(second.messagesAdded == 0)
    }

    /// Fills folders "scale-<count>-01", "-02", ... unless GreenMail already holds them (a re-run
    /// against the same server). Returns the folder names.
    static func seed(count: Int, folderSize: Int) throws -> [String] {
        let seeder = try GreenMailSeeder()
        let start = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"  // INTERNALDATE, e.g. 02-Jan-2025 14:03:09 +0000

        var folders: [String] = []
        for (position, first) in stride(from: 0, to: count, by: folderSize).enumerated() {
            let size = min(folderSize, count - first)
            let folder = "scale-\(count)-\(String(format: "%02d", position + 1))"
            folders.append(folder)
            if try seeder.messageCount(folder) == size { continue }
            if try seeder.messageCount(folder) != nil { try seeder.deleteFolder(folder) }
            try seeder.createFolder(folder)
            try seeder.appendMany(count: size, to: folder) { offset in
                let n = first + offset
                // Spread over ten years, so the archive gets many year/month folders, as in real life.
                let day = Date(timeIntervalSince1970: 1_420_070_400 + Double(n % 3650) * 86_400)
                return (GreenMailSeeder.message(id: "scale-\(n)@example.com", subject: "Scale message \(n)"), formatter.string(from: day))
            }
        }
        print("scale: \(count) messages in \(folders.count) folders ready in \(seconds(since: start))")
        return folders
    }

    static func runner(archive: ScratchDirectory, support: ScratchDirectory, folders: [String]) throws -> BackupRunner {
        let credentials = InMemoryCredentialStore()
        let host = try IntegrationEnvironment.requireHost()
        var config = AppConfig(destination: archive.url.path)
        try config.add(AccountConfig(
            email: IntegrationEnvironment.user, provider: .imap,
            endpoint: ServerEndpoint(host: host, port: Int(IntegrationEnvironment.plainPort)),
            includedFolders: folders
        ))
        try credentials.setPassword(IntegrationEnvironment.password, for: IntegrationEnvironment.user)
        return BackupRunner(config: config, credentials: credentials, supportDirectory: support.url) { account, password in
            NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email,
                                                            password: password, tls: .plaintextForTesting))
        }
    }

    /// The most memory this process has used so far (peak resident set size), in MB.
    static func peakMemoryMB() -> Int {
        #if canImport(Darwin)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) / 1_048_576  // macOS reports bytes
        #else
        // Not getrusage on Linux: its ru_maxrss carries over the parent's peak through fork and
        // exec, so the test process would report the size of `swift test` itself (400+ MB right
        // after a build in CI). VmHWM is this process's own peak, in kB.
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        let line = status.split(separator: "\n").first { $0.hasPrefix("VmHWM:") }
        let kilobytes = line.flatMap { Int($0.split(separator: " ", omittingEmptySubsequences: true).dropFirst().first ?? "") }
        return (kilobytes ?? Int.max / 1024) / 1024
        #endif
    }

    static func seconds(since start: Date) -> String {
        "\(Int(Date().timeIntervalSince(start))) s"
    }
}
