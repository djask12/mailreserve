// BackupCommand.swift — `mailreserve backup`: run a backup now and print what happened.

import ArgumentParser
import MailReserveKit

struct Backup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Back up all accounts (or the ones named) now.",
        discussion: "Only new mail is downloaded. An interrupted backup continues where it stopped next time."
    )

    @Option(help: "Back up only this account (repeat for several).") var account: [String] = []

    func run() async throws {
        let env = try CLIEnvironment.current()
        let runner = BackupRunner(
            config: try env.configStore.load(), credentials: env.credentials,
            supportDirectory: env.supportDirectory, makeService: env.makeService,
            retryPolicy: env.retryPolicy, sleep: env.sleep,
            // Per-folder and per-batch updates would flood the terminal; print the main steps only.
            progress: { update in if !update.isDetail { env.print(update.description) } }
        )
        let report = try await runner.run(only: account.isEmpty ? nil : account)

        for outcome in report.accounts {
            switch outcome.result {
            case .synced:
                guard let sync = outcome.report else { continue }
                env.print("\(outcome.email): \(outcome.messagesAdded) new, \(sync.linked) already archived, \(sync.deletedOnServer) newly deleted on the server")
                for folder in sync.folders where folder.added > 0 || folder.failed > 0 || folder.labelsUpdated > 0 {
                    var parts = ["\(folder.added) new"]
                    if folder.failed > 0 { parts.append("\(folder.failed) to retry") }
                    if folder.labelsUpdated > 0 { parts.append("labels updated on \(folder.labelsUpdated)") }
                    env.print("  \(folder.name): \(parts.joined(separator: ", "))")
                }
                sync.warnings.forEach { env.print("  warning: \($0)") }
                sync.errors.forEach { env.print("  error: \($0)") }
            case .pausedByProvider:
                env.print("\(outcome.email): paused after \(outcome.messagesAdded) new. The server kept asking to try again later; run the backup again later and it continues from here.")
            case .stopped:
                env.print("\(outcome.email): stopped after \(outcome.messagesAdded) new. The next backup continues from here.")
            case .failed(let message):
                env.print("\(outcome.email): failed\(outcome.messagesAdded > 0 ? " after \(outcome.messagesAdded) new" : ""). \(message)")
            }
        }
        env.print("Done: \(report.messagesAdded) new message(s).")
        if let log = report.logFile { env.print("Log: \(log.path)") }
        await env.indexAfterBackup()
        if report.status == .completedWithErrors { throw ExitCode.failure }
    }
}
