// SearchCommands.swift — `mailreserve search` finds emails in the archive; `mailreserve index`
// prepares the emails that can't be searched yet.

import ArgumentParser
import Foundation
import MailReserveKit

struct Search: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Find emails in the archive.",
        discussion: """
            All the words must appear; put words in quotes to find them together:
              mailreserve search invoice '"order number"' --from delta --after 2025-03-01
            """
    )

    @Argument(help: "Words to look for, anywhere in the email.") var words: [String] = []
    @Option(help: "Words in the sender's name or address.") var from: String = ""
    @Option(help: "Words in To, Cc or Bcc.") var to: String = ""
    @Option(help: "Words in the subject.") var subject: String = ""
    @Option(help: "Received on or after this day (YYYY-MM-DD).") var after: String?
    @Option(help: "Received before this day (YYYY-MM-DD).") var before: String?
    @Option(help: "Only this account.") var account: String?
    @Option(help: "Only this folder or Gmail label.") var folder: String?
    @Flag(help: "Only emails with an attachment.") var hasAttachment = false
    @Flag(help: "Best matches first, instead of newest first.") var best = false
    @Option(help: "How many to show.") var limit: Int = 20

    func validate() throws {
        guard limit > 0 else { throw ValidationError("--limit must be at least 1.") }
        guard !words.isEmpty || !from.isEmpty || !to.isEmpty || !subject.isEmpty || after != nil || before != nil
                || account != nil || folder != nil || hasAttachment else {
            throw ValidationError("Say what to look for: some words, or an option such as --from.")
        }
        for day in [after, before].compactMap({ $0 }) where Self.date(day) == nil {
            throw ValidationError("\"\(day)\" isn't a date like 2025-03-01.")
        }
    }

    func run() async throws {
        let env = try CLIEnvironment.current()
        guard let archive = try env.openSearch() else { return }
        let query = SearchQuery(
            text: words.joined(separator: " "), sender: from, recipient: to, subject: subject,
            after: after.flatMap(Self.date), before: before.flatMap(Self.date),
            accountID: account?.lowercased(), folder: folder, hasAttachment: hasAttachment ? true : nil,
            sort: best ? .bestMatch : .newestFirst
        )
        let hits = try archive.store.search(query, limit: limit)
        for hit in hits {
            env.print("\(Self.dayFormatter.string(from: hit.internalDate))  \(hit.sender ?? "(no sender)")  \(hit.subject ?? "(no subject)")")
            env.print("    \(archive.root.appendingPathComponent(hit.path).path)")
        }
        let count = hits.count < limit ? hits.count : try archive.store.count(query)
        env.print(count == 0 ? "Nothing found." : count > hits.count ? "Showing \(hits.count) of \(count) emails." : "\(count) email(s).")
        let progress = try archive.progress()
        if try !SearchIndexer(archive: archive).pending().isEmpty {
            env.print("Only \(progress.indexed) of \(progress.total) emails can be searched so far. To prepare the rest: mailreserve index")
        }
    }

    /// Days start at midnight on this Mac's clock.
    private static func date(_ day: String) -> Date? { day.count == 10 ? dayFormatter.date(from: day) : nil }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

struct Index: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Prepare emails for searching.",
        discussion: "Reads every email that can't be searched yet, newest first. Stop it any time with Control-C; it continues from there next time."
    )

    func run() async throws {
        let env = try CLIEnvironment.current()
        guard let archive = try env.openSearch() else { return }
        try await env.prepareSearch(archive)
    }
}

extension CLIEnvironment {
    /// More than this is left for `mailreserve index`, so a backup command doesn't run for hours more.
    static let indexAfterBackupLimit = 5_000

    /// The archive, or nil after printing why there's nothing to search.
    func openSearch(emptied: Bool = false) throws -> SearchArchive? {
        switch try SearchArchive.open(config: try configStore.load(), supportDirectory: supportDirectory, emptyingSearch: emptied) {
        case .ready(let archive): return archive
        case .noDestination: print("No backup folder set yet.")
        case .noBackups: print("No backups yet.")
        case .destinationUnavailable: print("The backup folder isn't available. Is the drive or NAS share mounted?")
        }
        return nil
    }

    /// Makes every email searchable and says how it went.
    func prepareSearch(_ archive: SearchArchive) async throws {
        switch try await index(archive) {
        case .finished:
            let progress = try archive.progress()
            print("Done: \(progress.indexed) emails can be searched.")
            let failures = try archive.store.failures()
            if let first = failures.min(by: { $0.key < $1.key }) { print("\(failures.count) couldn't be read. First reason: \(first.value)") }
        case .backupRunning:
            throw CLIError("A backup is running. When it's done, continue from here with: mailreserve index")
        case .archiveUnavailable:
            throw CLIError("The backup folder went away. When it's back, continue from here with: mailreserve index")
        case .stopped:
            print("Stopped. To continue from here: mailreserve index")
        }
    }

    func index(_ archive: SearchArchive) async throws -> SearchIndexer.Outcome {
        let print = self.print
        let steps = ProgressSteps()
        return try await SearchIndexer(archive: archive).run { progress in
            if steps.isNew(progress) { print("Preparing search: \(progress.indexed) of \(progress.total)") }
        }
    }

    /// Makes mail from the backup that just ran searchable. A problem here never fails the backup.
    func indexAfterBackup() async {
        do {
            guard case .ready(let archive) = try SearchArchive.open(config: try configStore.load(), supportDirectory: supportDirectory) else { return }
            let pending = try SearchIndexer(archive: archive).pending().count
            if pending == 0 { return }
            if pending > Self.indexAfterBackupLimit {
                print("\(pending) emails can't be searched yet. To prepare them: mailreserve index")
                return
            }
            _ = try await SearchIndexer(archive: archive).run()
        } catch {
            print("The backup is fine, but the new mail can't be searched yet: \(error)")
        }
    }
}

/// Picks one progress update per 1% of the archive, so the terminal isn't flooded.
final class ProgressSteps: @unchecked Sendable {
    // @unchecked: `last` is only touched while holding `lock`.
    private let lock = NSLock()
    private var last = -1

    func isNew(_ progress: SearchProgress) -> Bool { isNew(done: progress.indexed, total: progress.total) }

    func isNew(done: Int, total: Int) -> Bool {
        lock.withLock {
            let step = done * 100 / max(total, 1)
            defer { last = step }
            return step != last
        }
    }
}
