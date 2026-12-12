// FoldersView.swift — the Folders tab: pick an account, then tick the folders to back up.

import MailReserveKit
import SwiftUI

struct FoldersView: View {
    @State private var model: FoldersModel

    init(environment: AppEnvironment, cache: FolderListCache, onChange: @escaping @MainActor () -> Void) {
        _model = State(initialValue: FoldersModel(environment: environment, cache: cache, onChange: onChange))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.accounts.isEmpty {
                HStack {
                    Picker("Account", selection: $model.selectedID) {
                        ForEach(model.accounts) { account in
                            Text(account.email).tag(Optional(account.id))
                        }
                    }
                    .frame(maxWidth: 360)
                    Spacer()
                    Button("Reload") { Task { await model.loadFolders(reload: true) } }
                        .disabled(model.isLoading)
                }
            }
            if let note = model.gmailNote {
                Text(note).foregroundStyle(.secondary)
            }
            if model.isLoading {
                ProgressView("Asking the server for its folders...")
            }
            if let message = model.message {
                Text(message).foregroundStyle(.secondary)
            }
            if !model.rows.isEmpty {
                List(model.rows, id: \.name) { row in
                    Toggle(isOn: Binding(get: { row.isBackedUp }, set: { model.setBackedUp(row.name, $0) })) {
                        HStack {
                            Text(row.name)
                            if let detail = FoldersModel.detail(for: row) {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!row.canToggle)
                }
                Text("Changes apply from the next backup. Mail already backed up stays in the backup folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .onAppear { model.loadAccounts() }
        .task(id: model.selectedID) { await model.loadFolders() }
    }
}
