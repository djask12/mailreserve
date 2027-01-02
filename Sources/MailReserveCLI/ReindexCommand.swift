// ReindexCommand.swift — `mailreserve reindex` makes the search index again from the .eml files, and with
// --all the main index too.

import ArgumentParser
import Foundation
import MailReserveKit

struct Reindex: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Rebuild the search index from the backed-up files.",
        discussion: """
            Your .eml files are only read, never changed.

            With --all, the main index is rebuilt too. Use that on a new Mac, before the first backup there, or if \
            the index is damaged. Back up afterwards: that fills in folders, Gmail labels and "deleted on the server" \
            marks, without downloading your mail again. The old index is kept as index.previous.sqlite.
            """
    )

    @Flag(help: "Rebuild the main index too, not just the search index.") var all = false

    func run() async throws {
        let env = try CLIEnvironment.current()
        let config = try env.configStore.load()
        if all {
            try await rebuild(config, env)
        } else if let destination = config.destination, ArchiveLock.isHeld(at: URL(fileURLWithPath: destination, isDirectory: true)) {
            // Checked first, so search isn't emptied and then left that way.
            throw CLIError("A backup is running. Run this again when it's done.")
        }
        guard let archive = try env.openSearch(emptied: true) else { return }
        try await env.prepareSearch(archive)
    }

    private func rebuild(_ config: AppConfig, _ env: CLIEnvironment) async throws {
        env.print("Looking through the backup folder. This can take a few minutes on a NAS.")
        let steps = ProgressSteps()
        let report = try await IndexRebuilder(config: config, supportDirectory: env.supportDirectory).run { done, total in
            if steps.isNew(done: done, total: total) { env.print("Rebuilding the index: \(done) of \(total)") }
        }
        env.print("The new index has \(report.messages) emails.")
        if report.duplicates > 0 { env.print("\(report.duplicates) file(s) are second copies of the same email and were left out.") }
        if let first = report.unreadable.min(by: { $0.key < $1.key }) {
            env.print("\(report.unreadable.count) file(s) couldn't be read and are missing from it. First: \(first.key) (\(first.value))")
        }
        if report.oldIndex == .unreadable {
            env.print("The old index couldn't be read completely. The list of past backups, or labels of emails deleted from Gmail, may be missing.")
        }
        env.print("Back up next, to fill in folders and anything else the files don't contain. You can start it now: mailreserve backup")
        env.print("It pauses the next step, preparing search, which you can also continue later with: mailreserve index")
    }
}
