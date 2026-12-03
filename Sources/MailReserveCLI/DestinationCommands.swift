// DestinationCommands.swift — `mailreserve destination set | show`: where the .eml archive lives.

import ArgumentParser
import Foundation
import MailReserveKit

struct Destination: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Choose or show the backup folder (a local folder, external drive or NAS share).",
        subcommands: [Set.self, Show.self]
    )

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Use a folder as the backup destination.",
            discussion: "A NAS share must be mounted first (it appears under /Volumes). The folder is created if its parent exists."
        )

        @Argument(help: "Folder for the archive, e.g. ~/MailReserve or /Volumes/Mail/MailReserve.") var path: String

        func run() async throws {
            let env = try CLIEnvironment.current()
            let url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL

            let marker: ArchiveMarker
            do {
                marker = try DestinationSetup.prepare(url)
            } catch let error as DestinationSetupError {
                throw CLIError(error.description)
            }
            var config = try env.configStore.load()
            config.setDestination(url.path)
            try env.configStore.save(config)
            env.print("Backups will go to \(url.path)")
            env.print("Archive ID \(marker.archiveID.uuidString); its search index stays on this Mac.")
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the backup folder and whether it's available.")

        func run() async throws {
            let env = try CLIEnvironment.current()
            guard let destination = try env.configStore.load().destination else {
                env.print("No backup folder set. Choose one: mailreserve destination set <folder>")
                return
            }
            let status = DestinationCheck.check(URL(fileURLWithPath: destination))
            env.print("\(destination): \(status.message)")
        }
    }
}
