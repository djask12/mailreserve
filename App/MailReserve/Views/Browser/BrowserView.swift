// BrowserView.swift — the main window: accounts and folders, the emails in one of them or found by a
// search, and the email being read.

import MailReserveKit
import SwiftUI

struct BrowserView: View {
    let environment: AppEnvironment
    let coordinator: BackupCoordinator
    let searchIndex: SearchIndexController
    @State private var model: BrowserModel

    init(environment: AppEnvironment, coordinator: BackupCoordinator, searchIndex: SearchIndexController) {
        self.environment = environment
        self.coordinator = coordinator
        self.searchIndex = searchIndex
        _model = State(initialValue: BrowserModel(environment: environment))
    }

    var body: some View {
        Group {
            if let note = model.note {
                ContentUnavailableView {
                    Label("Nothing to show", systemImage: "archivebox")
                } description: {
                    Text(note).accessibilityIdentifier("browser.note")
                } actions: {
                    Button("Try Again") { Task { await model.reload() } }
                }
            } else if !model.isLoaded {
                ProgressView()
            } else {
                NavigationSplitView {
                    Sidebar(model: model).navigationSplitViewColumnWidth(min: 180, ideal: 230)
                } content: {
                    MessageList(model: model, progress: searchIndex.progress ?? model.searchProgress).navigationSplitViewColumnWidth(min: 260, ideal: 340)
                } detail: {
                    PreviewPane(model: model, openLink: environment.opener.openLink)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // When the window opens, and again each time a backup finishes.
        .task(id: coordinator.lastFinished?.finishedAt) { await model.reload() }
        .onChange(of: searchIndex.progress == nil) { _, hasEnded in
            if hasEnded { Task { await model.indexingEnded() } }
        }
        .alert("Couldn't open the email", isPresented: Binding(get: { model.openProblem != nil }, set: { if !$0 { model.openProblem = nil } })) {
        } message: {
            Text(model.openProblem ?? "")
        }
        .alert("Attachment", isPresented: Binding(get: { model.attachmentProblem != nil }, set: { if !$0 { model.attachmentProblem = nil } })) {
        } message: {
            Text(model.attachmentProblem ?? "")
        }
    }
}

private struct Sidebar: View {
    @Bindable var model: BrowserModel

    var body: some View {
        List(selection: $model.mailbox) {
            row("All Accounts", "tray.2", model.accounts.reduce(0) { $0 + $1.messages }).tag(Mailbox.everything)
            ForEach(model.accounts) { account in
                Section(account.id) {
                    row("All Mail", "tray.full", account.messages).tag(Mailbox.account(account.id))
                    ForEach(account.folders) { folder in
                        row(folder.name, folder.isMissing ? "archivebox" : "folder", folder.messages)
                            .help(folder.isMissing ? "\(folder.name): no longer on the server, kept here" : folder.name)
                            .tag(folder.mailbox)
                    }
                    ForEach(account.labels) { label in
                        row(label.name, "tag", label.messages).tag(label.mailbox)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("browser.sidebar")
        .onChange(of: model.mailbox) { Task { await model.loadList() } }
    }

    private func row(_ name: String, _ symbol: String, _ count: Int) -> some View {
        Label(name, systemImage: symbol).lineLimit(1).truncationMode(.middle).badge(count)
    }
}

private struct MessageList: View {
    @Bindable var model: BrowserModel
    /// How much can be searched, while that isn't everything.
    let progress: SearchProgress?

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.rows, id: \.rowID) { message in
                MessageRow(message: message)
                    .tag(message.rowID)
                    .onAppear { Task { await model.loadMore(after: message) } }
            }
        }
        .accessibilityIdentifier("browser.list")
        // Double-click or Return opens it; a right click shows the menu.
        .contextMenu(forSelectionType: Int64.self) { ids in
            if let id = ids.first {
                Button("Open in Mail") { Task { await model.openInMail(id) } }
                Button("Show in Finder") { model.showInFinder(id) }
            }
        } primaryAction: { ids in
            if let id = ids.first { Task { await model.openInMail(id) } }
        }
        .overlay {
            if let problem = model.listProblem {
                Text(problem).foregroundStyle(.secondary).padding()
            } else if model.isLoadingList && model.rows.isEmpty {
                ProgressView()
            } else if model.filters.isActive && model.rows.isEmpty {
                Text("No emails found").foregroundStyle(.secondary)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { SearchBar(model: model) }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 2) {
                Text(SummaryModel.emails(model.total)).accessibilityIdentifier("browser.total")
                if model.filters.isActive, let progress {
                    Text("Searching \(progress.indexed.formatted()) of \(progress.total.formatted()) emails so far")
                        .accessibilityIdentifier("search.progress")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 5).background(.bar)
        }
        .onChange(of: model.selection) { Task { await model.loadPreview() } }
    }
}

private extension MessageRecord {
    /// Not optional like `id`: the list only recognises a selection of exactly the type it was told.
    /// Messages read from the index always have a number.
    var rowID: Int64 { id ?? 0 }
}

private struct MessageRow: View {
    let message: MessageRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(MessageText.senderName(message.sender)).fontWeight(.medium).lineLimit(1)
                Spacer()
                Text(message.internalDate.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                if message.deletedOnServer { DeletedMark() }
                Text(MessageText.subject(message.subject)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct DeletedMark: View {
    var body: some View {
        Image(systemName: "archivebox")
            .font(.caption).foregroundStyle(.secondary)
            .help("Deleted on the server, kept here")
            .accessibilityLabel("Deleted on the server")
    }
}

private struct PreviewPane: View {
    let model: BrowserModel
    let openLink: @MainActor (URL) -> Void

    var body: some View {
        switch model.preview {
        case .nothing:
            Text("No email selected").foregroundStyle(.secondary)
        case .loading:
            ProgressView()
        case .problem(let problem):
            ContentUnavailableView("Can't show this email", systemImage: "exclamationmark.triangle", description: Text(problem))
        case .email(let email):
            VStack(spacing: 0) {
                header(email)
                Divider()
                if !email.attachments.isEmpty {
                    AttachmentList(model: model, attachments: email.attachments)
                    Divider()
                }
                if email.hasRemoteImages && !email.showsRemoteImages { imageBar }
                MessageWebView(email: email, openLink: openLink)
            }
        }
    }

    private var imageBar: some View {
        HStack {
            Label("Remote images are blocked", systemImage: "photo")
                .help("Loading them tells the sender that you opened this email, when, and from which internet address.")
            Spacer()
            Button("Load Images") { model.loadRemoteImages() }
                .help("Only for this email, until you open another one")
                .accessibilityIdentifier("preview.loadImages")
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.quaternary.opacity(0.5))
    }

    private func header(_ email: BrowserModel.OpenEmail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(MessageText.subject(email.message.subject)).font(.title3.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(3)
                    .accessibilityIdentifier("preview.subject")
                Spacer()
                Button("Open in Mail") { if let id = email.record.id { Task { await model.openInMail(id) } } }
            }
            Text("From: \(email.message.from ?? "(unknown)")").lineLimit(2)
            if !email.message.recipients.isEmpty { Text("To: \(email.message.recipients)").lineLimit(2).help(email.message.recipients) }
            Text(Formatting.full(email.record.internalDate))
            if email.record.deletedOnServer { Label("Deleted on the server, kept here", systemImage: "archivebox") }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}

/// Wording for the list and the preview.
enum MessageText {
    static func subject(_ subject: String?) -> String {
        subject.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } ?? "(no subject)"
    }

    /// "Ann Lee" from "\"Ann Lee\" <ann@example.com>"; the address when there's no name.
    static func senderName(_ sender: String?) -> String {
        guard let sender, !sender.isEmpty else { return "(no sender)" }
        guard let bracket = sender.lastIndex(of: "<") else { return sender }
        let name = sender[..<bracket].trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
        return name.isEmpty ? sender.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) : name
    }
}
