// SurveyCommand.swift — `mailreserve survey <email>`: how many messages the server shows per folder,
// without downloading anything. Compare with the provider's web interface to check that all your
// mail is reachable.

import ArgumentParser
import MailReserveKit

struct Survey: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Count the messages the server shows in each folder (downloads nothing).",
        discussion: "Compare the counts with your provider's website. A folder showing exactly 10,000 may be hiding older mail."
    )

    @Argument(help: "The account's email address.") var email: String

    func run() async throws {
        let env = try CLIEnvironment.current()
        let (_, account) = try env.account(email)
        let password = try env.password(for: account)
        env.print("Counting messages on \(account.endpoint.host)...")
        let lines = try await env.makeService(account, password).withSession { try await FolderSurvey.run(session: $0) }
        for line in lines {
            env.print("  \(line.folder): \(line.exists.map(String.init) ?? "-")\(line.concern.map { "  <- \($0)" } ?? "")")
        }
        env.print("Total: \(lines.compactMap(\.exists).reduce(0, +)) messages in \(lines.count) folders.")
    }
}
