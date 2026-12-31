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
        case .notOnServer: return "No longer on the server"
        }
    }

    /// SF Symbol shown next to the wording, so the result never depends on color alone.
    static func symbol(_ check: ServerCheck) -> String {
        switch check {
        case .notChecked: return "minus.circle"
        case .matches: return "checkmark.circle.fill"
        case .missing, .serverMayHideMail: return "exclamationmark.triangle.fill"
        case .moreThanServer: return "plus.circle"
        case .notOnServer: return "archivebox"
        }
    }

    /// The tooltip, and the text behind a folder's info button.
    static func explain(_ folder: FolderSummary) -> String {
        if folder.serverCheck == .notOnServer {
            let noticed = folder.missingSince.map { " MailReserve noticed on \(Formatting.full($0))." } ?? ""
            return "This folder was deleted or renamed on the server.\(noticed) Everything backed up from it is still in your backup folder."
        }
        guard let count = folder.serverCount, let checkedAt = folder.serverCheckedAt else {
            return "The next backup compares this folder with the server. Folders unticked in the Folders tab aren't compared."
        }
        let onServer = "\(count.formatted()) on the server on \(Formatting.full(checkedAt))."
        guard folder.deletedOnServer > 0 else { return "\(folder.messages.formatted()) backed up, \(onServer)" }
        return "\(folder.messages.formatted()) backed up, including \(folder.deletedOnServer.formatted()) since deleted on the server. \(onServer)"
    }

    /// The text behind an account's info button; nil when the result explains itself.
    static func explain(_ account: AccountSummary) -> String? {
        switch account.serverCheck {
        case .notChecked where !account.isBackedUp:
            return "This account was removed from MailReserve, so it's no longer compared with the server."
        case .notChecked:
            return "Each backup counts the emails on the server and compares them with what's saved here. "
                + "The result appears after the next backup finishes. To check now, choose Back Up Now from the MailReserve menu. "
                + "If only some folders say this, they may be unticked in the Folders tab."
        case .notOnServer:
            return "All of this account's backed-up folders were deleted or renamed on the server. Their emails are still in your backup folder."
        case .matches, .missing, .moreThanServer, .serverMayHideMail:
            return nil
        }
    }

    /// The folders to list: all of them, or only those still on the server.
    static func folders(_ account: AccountSummary, showMissing: Bool) -> [FolderSummary] {
        showMissing ? account.folders : account.folders.filter { $0.serverCheck != .notOnServer }
    }

    /// "2 folders no longer on the server, kept here"; nil when there are none. Says so when they're
    /// hidden, so a shorter list never looks like lost mail.
    static func missingFolders(_ account: AccountSummary, shown: Bool = true) -> String? {
        let count = account.missingFolders
        guard count > 0 else { return nil }
        return "\(count.formatted()) \(count == 1 ? "folder" : "folders") no longer on the server, kept here\(shown ? "" : " (hidden)")"
    }

    /// "23,078 deleted there, kept here", under a folder that's still on the server.
    static func kept(_ folder: FolderSummary) -> String? {
        guard folder.serverCheck != .notOnServer, folder.deletedOnServer > 0 else { return nil }
        return "\(folder.deletedOnServer.formatted()) deleted on the server, kept here"
    }
}
