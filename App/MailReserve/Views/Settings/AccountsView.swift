// AccountsView.swift — the Accounts tab: the accounts being backed up, Add Account, Change Password
// and Remove.

import MailReserveKit
import SwiftUI

struct AccountsView: View {
    @State private var model: AccountsModel
    /// The open Add Account / Change Password sheet, if any.
    @State private var editor: AccountEditorModel?
    @State private var removing: AccountConfig?

    init(environment: AppEnvironment, folderLists: FolderListCache, onChange: @escaping @MainActor () -> Void) {
        _model = State(initialValue: AccountsModel(environment: environment, folderLists: folderLists, onChange: onChange))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.accounts.isEmpty {
                Text("No accounts yet. Add your Gmail, Yahoo or other IMAP account. You'll need an app password: see the README.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("accounts.empty")
                Spacer()
            } else {
                List(model.accounts) { account in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(account.email)
                            Text(AccountsModel.serverDescription(account))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Change Password...") { editor = model.makePasswordEditor(for: account) }
                        Button("Remove...") { removing = account }
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Button("Add Account...") { editor = model.makeAddEditor() }
                    .accessibilityIdentifier("accounts.add")
                Spacer()
                Text("Accounts added with the mailreserve command appear here too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear { model.load() }
        .sheet(item: $editor) { editor in
            AccountEditorView(model: editor) { saved in
                self.editor = nil
                if saved { model.didSave(editor) }
            }
        }
        .confirmationDialog(
            "Remove \(removing?.email ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { account in
            Button("Remove", role: .destructive) { model.remove(account) }
        } message: { _ in
            Text("Its saved app password is deleted. Mail already backed up stays in the backup folder.")
        }
    }
}
