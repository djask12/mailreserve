// MailReserveMain.swift — the `mailreserve` executable. All commands live in MailReserveCLI (so
// tests can run them); this root just borrows MailReserveCommand's configuration and subcommands.

import ArgumentParser
import MailReserveCLI

@main
struct MailReserveMain: AsyncParsableCommand {
    static let configuration = MailReserveCommand.configuration
}
