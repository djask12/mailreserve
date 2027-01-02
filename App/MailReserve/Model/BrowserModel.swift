// BrowserModel.swift — the main window's state: the mailboxes in the sidebar, the emails of the chosen
// one (a page at a time), the search that narrows them down, and the email being read.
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
        var attachments: [EmailAttachment]
        /// It has pictures on a server, which are loaded only when asked for.
        var hasRemoteImages: Bool
        var showsRemoteImages = false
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

    /// Set by the sidebar; the view then calls `loadList`.
    var mailbox: Mailbox? = .everything
    /// Set by the search bar; the view then calls `loadList`.
    var filters = SearchFilters()
    /// How much of the archive can be searched, when that's not everything yet.
    private(set) var searchProgress: SearchProgress?
    /// How many emails the mailbox has, or the search found; `rows` may hold only the first of them.
    private(set) var total = 0
    private(set) var rows: [MessageRecord] = []
    private(set) var listProblem: String?
    private(set) var isLoadingList = false

    /// Set by the list; the view then calls `loadPreview`.
    var selection: Int64?
    private(set) var preview = Preview.nothing
    /// Why the last "Open in Mail" didn't work.
    var openProblem: String?
    /// Why an attachment couldn't be opened or saved.
    var attachmentProblem: String?

    private let environment: AppEnvironment
    private var browser: ArchiveBrowser?
    private var search: SearchArchive?
    private var searchProblem: String?
    private var ids: [Int64] = []
    /// What `rows` shows, or will once it's loaded.
    private var shown: (mailbox: Mailbox, filters: SearchFilters)?
    private var listWork: Task<([Int64], [MessageRecord]), any Error>?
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
            // The search index can be busy for a moment while mail is added to it. Browsing doesn't wait.
            if !filters.isActive { await loadList() }
            await openSearch()
            if filters.isActive { await loadList() }
            await updateSearchProgress()
        case .success((.noDestination, _)): clear("No backup folder chosen yet. Choose one in Settings.")
        case .success((.noBackups, _)): clear("No backups yet. Choose Back Up Now in the MailReserve menu.")
        case .success((.destinationUnavailable, _)): clear(DestinationStatus.missing(volumeLikelyUnmounted: true).message)
        case .failure(let error): clear("Couldn't open the backup: \(error)")
        }
    }

    private func clear(_ note: String) {
        self.note = note
        browser = nil
        (search, searchProblem, searchProgress) = (nil, nil, nil)
        listWork?.cancel()
        accounts = []
        (ids, rows, total, shown) = ([], [], 0, nil)
        isLoadingList = false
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

    /// Lists the chosen mailbox, or what the search finds in it. Listing the same thing again keeps as many
    /// rows as there were.
    func loadList() async {
        guard let browser, let mailbox else { return }
        listLoad += 1
        let load = listLoad
        listWork?.cancel()
        let filters = self.filters
        let isSame = shown?.mailbox == mailbox && shown?.filters == filters
        let isTyping = filters.isActive && shown?.mailbox == mailbox
            && (shown?.filters.text != filters.text || shown?.filters.sender != filters.sender)
        let wanted = isSame ? max(rows.count, Self.pageSize) : Self.pageSize
        if shown?.mailbox != mailbox {
            rows = []
            total = 0
            selection = nil
        }
        // While searching, the old rows stay until the new ones are there, so the list doesn't flicker.
        shown = (mailbox, filters)
        isLoadingList = true
        if filters.isActive, search == nil {
            // Still being opened: `reload` comes back here when it's done.
            if let searchProblem { showList(.failure(SearchUnavailable(description: searchProblem))) }
            return
        }
        let store = search?.store
        let work = Task.detached(priority: .userInitiated) { () -> ([Int64], [MessageRecord]) in
            let ids: [Int64]
            if filters.isActive, let store {
                // Waits for a short pause in the typing. The next letter cancels this task.
                if isTyping { try await Task.sleep(for: .milliseconds(200)) }
                ids = try await store.messageIDs(filters.query(in: mailbox))
            } else {
                ids = try browser.messageIDs(in: mailbox)
            }
            return (ids, try browser.messages(ids.prefix(wanted)))
        }
        listWork = work
        let result = await work.result
        guard load == listLoad else { return }
        showList(result)
    }

    private func showList(_ result: Result<([Int64], [MessageRecord]), any Error>) {
        isLoadingList = false
        switch result {
        case .success((let ids, let rows)):
            (self.ids, self.rows, total, listProblem) = (ids, rows, ids.count, nil)
            if let selection, !ids.contains(selection) { self.selection = nil }
        case .failure(let error):
            (ids, rows, total) = ([], [], 0)
            listProblem = filters.isActive ? "Couldn't search: \(error)" : "Couldn't list these emails: \(error)"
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

    // MARK: Search

    private struct SearchUnavailable: Error, CustomStringConvertible {
        var description: String
    }

    /// The chips under the search box: what narrows the search down, and can be removed.
    var chips: [SearchFilters.Chip] {
        guard filters.isActive else { return [] }
        return (mailbox == .everything ? [] : [.mailbox]) + filters.chips
    }

    func title(of chip: SearchFilters.Chip) -> String {
        guard chip == .mailbox else { return filters.title(of: chip) }
        switch mailbox {
        case .folder, .label:
            let items = accounts.flatMap { $0.folders + $0.labels }
            return "In: \(items.first { $0.mailbox == mailbox }?.name ?? "")"
        case .account(let id): return "In: \(id)"
        case .everything, nil: return "In: All Accounts"
        }
    }

    func remove(_ chip: SearchFilters.Chip) {
        if chip == .mailbox { mailbox = .everything } else { filters.remove(chip) }
    }

    /// The background indexing has ended: more mail can be found now.
    func indexingEnded() async {
        await updateSearchProgress()
        if filters.isActive { await loadList() }
    }

    private func openSearch() async {
        let environment = self.environment
        let result = await Self.inBackground {
            try SearchArchive.open(config: try environment.configStore.load(), supportDirectory: environment.supportDirectory)
        }
        guard browser != nil else { return }  // the backup folder went away meanwhile
        switch result {
        case .success(.ready(let archive)): (search, searchProblem) = (archive, nil)
        case .success: (search, searchProblem) = (nil, "the backup folder isn't available.")
        case .failure(let error): (search, searchProblem) = (nil, String(describing: error))
        }
    }

    private func updateSearchProgress() async {
        guard let search else { return }
        let result = await Self.inBackground { () -> SearchProgress? in
            // Not just "fewer than all": a few emails may never be readable, and that's not unfinished.
            try SearchIndexer(archive: search).pending().isEmpty ? nil : try search.progress()
        }
        if case .success(let progress) = result { searchProgress = progress }
    }

    // MARK: Preview

    /// Reads the selected email.
    func loadPreview() async {
        previewLoad += 1
        let load = previewLoad
        guard let browser, let selection, let record = record(selection) else {
            preview = .nothing
            return
        }
        // Still open, for example after a backup finished.
        if case .email(let open) = preview, open.record == record { return }
        preview = .loading
        let result = await Self.inBackground { () -> OpenEmail in
            let message = try browser.read(record)
            return OpenEmail(
                record: record, message: message, page: PreviewPage.html(for: message),
                attachments: EmailAttachment.all(in: message), hasRemoteImages: PreviewPage.hasRemoteImages(message)
            )
        }
        guard load == previewLoad else { return }
        switch result {
        case .success(let email): preview = .email(email)
        case .failure(let error): preview = .problem(String(describing: error))
        }
    }

    /// Shows the open email again with its pictures from the internet. Only this once: opening any email,
    /// this one included, starts with them blocked.
    func loadRemoteImages() {
        guard case .email(var email) = preview, email.hasRemoteImages, !email.showsRemoteImages else { return }
        email.showsRemoteImages = true
        email.page = PreviewPage.html(for: email.message, remoteImages: true)
        preview = .email(email)
    }

    // MARK: Attachments

    /// Opens a temporary copy.
    func open(_ attachment: EmailAttachment) async {
        guard attachment.canBeOpened else { return }
        let directory = environment.temporaryCopies
        do {
            let copy = try await Self.inBackground { try attachment.temporaryCopy(in: directory) }.get()
            try await environment.opener.openFile(copy)
        } catch {
            attachmentProblem = "“\(attachment.name)” couldn't be opened: \(error.localizedDescription)"
        }
    }

    /// Asks where to, and saves it there.
    func save(_ attachment: EmailAttachment) async {
        guard let root = browser?.root, let file = await environment.opener.chooseSaveLocation(name: attachment.name) else { return }
        let result = await Self.inBackground { () -> Bool in
            // The backup folder holds only what backups put there.
            guard !Self.contains(root, file) else { return false }
            try attachment.write(to: file)
            return true
        }
        switch result {
        case .success(true): break
        case .success(false): attachmentProblem = "“\(attachment.name)” wasn't saved. Choose a folder outside your backup folder."
        case .failure(let error): attachmentProblem = "“\(attachment.name)” couldn't be saved: \(error.localizedDescription)"
        }
    }

    /// Compares the real folders, so a link or different capital letters can't get around it.
    private nonisolated static func contains(_ root: URL, _ file: URL) -> Bool {
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(
            &relationship, ofDirectoryAt: root.resolvingSymlinksInPath(),
            toItemAt: file.deletingLastPathComponent().resolvingSymlinksInPath()
        )
        return relationship != .other
    }

    // MARK: Open in Mail

    /// Opens a copy of the email in Mail, so nothing can change the file in the archive.
    func openInMail(_ id: Int64) async {
        guard let browser, let record = record(id) else { return }
        let directory = environment.temporaryCopies
        switch await Self.inBackground({ try browser.copy(record, into: directory) }) {
        case .success(let copy): environment.opener.openInMail(copy)
        case .failure(let error): openProblem = String(describing: error)
        }
    }

    func showInFinder(_ id: Int64) {
        guard let browser, let record = record(id) else { return }
        environment.opener.showInFinder(browser.fileURL(record))
    }

    /// The open email counts too: after new mail or a new search, it can be further down than what's loaded.
    private func record(_ id: Int64) -> MessageRecord? {
        if let row = rows.first(where: { $0.id == id }) { return row }
        if case .email(let open) = preview, open.record.id == id { return open.record }
        return nil
    }

    private static func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, any Error> {
        await Task.detached(priority: .userInitiated) { Result { try work() } }.value
    }
}
