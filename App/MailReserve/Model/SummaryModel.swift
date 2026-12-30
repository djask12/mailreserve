// SummaryModel.swift — the Summary tab in Settings: loads the archive's totals from its index and puts
// them into words.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class SummaryModel {
    private(set) var summary: ArchiveSummary?
    /// Shown instead of the numbers when there are none to show.
    private(set) var note: String?
    private(set) var isLoading = false

    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        let environment = self.environment
        // Off the main thread: reading the NAS folder or a big index can be slow.
        let result = await Task.detached { () -> Result<ArchiveSummary.Result, Error> in
            Result { try ArchiveSummary.load(config: try environment.configStore.load(), supportDirectory: environment.supportDirectory) }
        }.value

        summary = nil
        note = nil
        switch result {
        case .success(.summary(let loaded)): summary = loaded
        case .success(.noDestination): note = "No backup folder chosen yet."
        case .success(.noBackups): note = "No backups yet."
        case .success(.destinationUnavailable):
            note = "The backup folder isn't available, so its summary can't be read. Is the drive or NAS share mounted?"
        case .failure(let error): note = "Couldn't read the summary: \(error)"
        }
    }

    // MARK: Wording

    static func emails(_ count: Int) -> String {
        "\(count.formatted()) \(count == 1 ? "email" : "emails")"
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    /// "24.7 GB · Jan 2013 to Dec 2026"
    static func details(_ account: AccountSummary) -> String {
        guard let oldest = account.oldest, let newest = account.newest else { return "Nothing backed up yet" }
        let month = Date.FormatStyle.dateTime.month(.abbreviated).year()
        let (first, last) = (oldest.formatted(month), newest.formatted(month))
        return "\(size(account.bytes)) · \(first == last ? first : "\(first) to \(last)")"
    }

    static func describe(_ check: ServerCheck) -> String {
        switch check {
        case .notChecked: return "Not checked yet"
        case .matches: return "Matches the server"
        case .missing(let count): return "\(count.formatted()) not backed up yet"
        case .moreThanServer(let count): return "\(count.formatted()) more than the server"
        case .serverMayHideMail: return "Yahoo may be hiding older mail"
        }
    }

    /// SF Symbol shown next to the wording, so the result never depends on color alone.
    static func symbol(_ check: ServerCheck) -> String {
        switch check {
        case .notChecked: return "minus.circle"
        case .matches: return "checkmark.circle.fill"
        case .missing, .serverMayHideMail: return "exclamationmark.triangle.fill"
        case .moreThanServer: return "info.circle"
        }
    }

    /// The tooltip: both counts, and when they were compared.
    static func explain(_ folder: FolderSummary) -> String {
        guard let count = folder.serverCount, let checkedAt = folder.serverCheckedAt else {
            return "The next backup that includes this folder compares it with the server."
        }
        return "\(folder.messages.formatted()) backed up, \(count.formatted()) on the server on \(Formatting.full(checkedAt))."
    }
}
