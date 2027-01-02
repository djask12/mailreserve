// BrowserModel.swift — the main window's state: the mailboxes in the sidebar, the emails of the chosen
// one (a page at a time) and the email being read.
//
// Everything slow happens off the main thread. The user can click on while something loads, so each step
// checks that its result is still wanted before showing it.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class BrowserModel {
    /// The email in the preview pane.
    struct OpenEmail: Sendable {
        var record: MessageRecord
        var message: MIMEMessage
        var page: String
    }

    enum Preview: Sendable {
        case nothing
        case loading
        case email(OpenEmail)
        case problem(String)
    }

    static let pageSize = 200

    private(set) var accounts: [BrowserAccount] = []
    /// Shown instead of everything else when there's nothing to browse.
    private(set) var note: String?
    /// False until the first load is done.
    private(set) var isLoaded = false

    /// Set by the sidebar; the view then calls `loadMailbox`.
    var mailbox: Mailbox? = .everything
    /// How many emails the mailbox has; `rows` may hold only the first of them.
    private(set) var total = 0
    private(set) var rows: [MessageRecord] = []
    private(set) var listProblem: String?
    private(set) var isLoadingList = false

    /// Set by the list; the view then calls `loadPreview`.
    var selection: Int64?
    private(set) var preview = Preview.nothing
    /// Why the last "Open in Mail" didn't work.
    var openProblem: String?

    private let environment: AppEnvironment
    private var browser: ArchiveBrowser?
    private var ids: [Int64] = []
    private var shownMailbox: Mailbox?
    private var isLoadingMore = false
    /// Count the loads, to recognise one that was overtaken by a newer one.
    private var listLoad = 0
    private var previewLoad = 0

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    // MARK: Sidebar

    /// Opens the index again: when the window opens and after each backup. Keeps what's selected.
    func reload() async {
        let environment = self.environment
        let result = await Self.inBackground { () -> (ArchiveBrowser.Result, [BrowserAccount]) in
            let result = try ArchiveBrowser.open(config: try environment.configStore.load(), supportDirectory: environment.supportDirectory)
            guard case .ready(let browser) = result else { return (result, []) }
            return (result, try browser.accounts())
        }
        isLoaded = true
        switch result {
        case .success((.ready(let browser), let accounts)):
            self.browser = browser
            self.accounts = accounts
            note = nil
            if let mailbox, !isListed(mailbox) { self.mailbox = .everything }
            await loadMailbox()
        case .success((.noDestination, _)): clear("No backup folder chosen yet. Choose one in Settings.")
        case .success((.noBackups, _)): clear("No backups yet. Choose Back Up Now in the MailReserve menu.")
        case .success((.destinationUnavailable, _)): clear(DestinationStatus.missing(volumeLikelyUnmounted: true).message)
        case .failure(let error): clear("Couldn't open the backup: \(error)")
        }
    }

    private func clear(_ note: String) {
        self.note = note
        browser = nil
        accounts = []
        (ids, rows, total, shownMailbox) = ([], [], 0, nil)
        selection = nil
        preview = .nothing
        listLoad += 1
        previewLoad += 1
    }

    private func isListed(_ mailbox: Mailbox) -> Bool {
        switch mailbox {
        case .everything: return true
        case .account(let id): return accounts.contains { $0.id == id }
        case .folder, .label: return accounts.contains { ($0.folders + $0.labels).contains { $0.mailbox == mailbox } }
        }
    }

    // MARK: List

    /// Lists the chosen mailbox. Listing the same one again keeps as many rows as there were.
    func loadMailbox() async {
        guard let browser, let mailbox else { return }
        listLoad += 1
        let load = listLoad
        let isSame = mailbox == shownMailbox
        let wanted = isSame ? max(rows.count, Self.pageSize) : Self.pageSize
        if !isSame {
            rows = []
            total = 0
            selection = nil
            shownMailbox = mailbox
        }
        isLoadingList = true
        let result = await Self.inBackground { () -> ([Int64], [MessageRecord]) in
            let ids = try browser.messageIDs(in: mailbox)
            return (ids, try browser.messages(ids.prefix(wanted)))
        }
        guard load == listLoad else { return }
        isLoadingList = false
        switch result {
        case .success((let ids, let rows)):
            (self.ids, self.rows, total, listProblem) = (ids, rows, ids.count, nil)
            if let selection, !ids.contains(selection) { self.selection = nil }
        case .failure(let error):
            (ids, rows, total) = ([], [], 0)
            listProblem = "Couldn't list these emails: \(error)"
        }
    }

    /// Adds the next page. Called when `row` comes into view, and does something only near the end.
    func loadMore(after row: MessageRecord) async {
        guard let browser, !isLoadingMore, !isLoadingList, rows.count < ids.count,
              rows.suffix(Self.pageSize / 4).contains(where: { $0.id == row.id }) else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let load = listLoad
        let next = Array(ids[rows.count..<min(rows.count + Self.pageSize, ids.count)])
        let result = await Self.inBackground { try browser.messages(next) }
        guard load == listLoad, case .success(let page) = result else { return }
        rows += page
    }

    // MARK: Preview

    /// Reads the selected email.
    func loadPreview() async {
        previewLoad += 1
        let load = previewLoad
        guard let browser, let record = rows.first(where: { $0.id == selection }) else {
            preview = .nothing
            return
        }
        // Still open, for example after a backup finished.
        if case .email(let open) = preview, open.record == record { return }
        preview = .loading
        let result = await Self.inBackground { () -> OpenEmail in
            let message = try browser.read(record)
            return OpenEmail(record: record, message: message, page: PreviewPage.html(for: message))
        }
        guard load == previewLoad else { return }
        switch result {
        case .success(let email): preview = .email(email)
        case .failure(let error): preview = .problem(String(describing: error))
        }
    }

    // MARK: Open in Mail

    /// Opens a copy of the email in Mail, so nothing can change the file in the archive.
    func openInMail(_ id: Int64) async {
        guard let browser, let record = rows.first(where: { $0.id == id }) else { return }
        let directory = environment.temporaryCopies
        switch await Self.inBackground({ try browser.copy(record, into: directory) }) {
        case .success(let copy): environment.opener.openInMail(copy)
        case .failure(let error): openProblem = String(describing: error)
        }
    }

    func showInFinder(_ id: Int64) {
        guard let browser, let record = rows.first(where: { $0.id == id }) else { return }
        environment.opener.showInFinder(browser.fileURL(record))
    }

    private static func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, any Error> {
        await Task.detached(priority: .userInitiated) { Result { try work() } }.value
    }
}
