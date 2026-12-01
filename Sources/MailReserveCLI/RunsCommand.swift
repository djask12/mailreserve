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
        guard let destination = try env.configStore.load().destination else {
            env.print("No backup folder set yet.")
            return
        }
        guard let marker = try ArchiveMarker.open(at: URL(fileURLWithPath: destination)) else {
            env.print("No backups yet.")
            return
        }
        let index = try IndexStore(url: marker.indexURL(supportDirectory: env.supportDirectory))
        let runs = try index.runs(limit: limit)
        guard !runs.isEmpty else {
            env.print("No backups yet.")
            return
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        for run in runs {
            env.print("\(formatter.string(from: run.startedAt))  \(Self.label(run.status))  \(run.messagesAdded) new")
            if errors, let id = run.id {
                for error in try index.errors(runID: id) { env.print("    \(error.message)") }
            }
        }
    }

    static func label(_ status: RunStatus) -> String {
        switch status {
        case .running: return "running or interrupted"
        case .succeeded: return "succeeded"
        case .completedWithErrors: return "finished with errors"
        case .pausedByProvider: return "paused by the provider"
        case .failed: return "failed"
        }
    }
}
