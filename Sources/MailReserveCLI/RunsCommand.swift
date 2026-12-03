// RunsCommand.swift — `mailreserve runs`: recent backups and any errors.

import ArgumentParser
import Foundation
import MailReserveKit

struct Runs: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show recent backups.")

    @Option(help: "How many to show.") var limit: Int = 10
    @Flag(help: "Also list each run's errors.") var errors = false

    func run() async throws {
        let env = try CLIEnvironment.current()
        let history = try RunHistory.recent(
            config: try env.configStore.load(), supportDirectory: env.supportDirectory, limit: limit, includeErrors: errors
        )
        switch history {
        case .noDestination:
            env.print("No backup folder set yet.")
        case .destinationUnavailable:
            env.print("The backup folder isn't available, so its history can't be read. Is the drive or NAS share mounted?")
        case .noBackups:
            env.print("No backups yet.")
        case .runs(let summaries):
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            for summary in summaries {
                let run = summary.run
                env.print("\(formatter.string(from: run.startedAt))  \(run.status.displayName)  \(run.messagesAdded) new")
                for error in summary.errors { env.print("    \(error.message)") }
            }
        }
    }
}
