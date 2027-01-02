// MailReserveCommand.swift — the `mailreserve` command and its subcommands.

import ArgumentParser
import MailReserveKit

public struct MailReserveCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "mailreserve",
        abstract: "Back up Gmail, Yahoo and other IMAP mail to plain .eml files you own.",
        discussion: """
            First time:
              mailreserve destination set ~/MailReserve        (or a NAS share under /Volumes)
              mailreserve account add gmail you@gmail.com
              mailreserve backup
            """,
        version: MailReserveKit.version,
        subcommands: [Account.self, Destination.self, Folders.self, Backup.self, Search.self, Index.self, Reindex.self, Runs.self, Survey.self]
    )

    public init() {}
}

extension Provider: ExpressibleByArgument {}
