// AccountEditorView.swift — the sheet for adding an account or entering a new app password: the form,
// Test Connection, and Add/Save (enabled once the connection test passes).

import MailReserveKit
import SwiftUI

struct AccountEditorView: View {
    @Bindable var model: AccountEditorModel
    /// Called with true after saving, false on Cancel.
    let onDone: (Bool) -> Void

    private var isAdding: Bool { model.mode == .add }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.title).font(.headline)
            Form {
                if isAdding {
                    TextField("Email address", text: $model.email, prompt: Text("you@yahoo.com"))
                        .accessibilityIdentifier("account.email")
                    Picker("Provider", selection: Binding(get: { model.provider }, set: { model.chosenProvider = $0 })) {
                        Text("Gmail").tag(Provider.gmail)
                        Text("Yahoo").tag(Provider.yahoo)
                        Text("Other (IMAP)").tag(Provider.imap)
                    }
                    .accessibilityIdentifier("account.provider")
                    if model.provider == .imap {
                        TextField("IMAP server", text: $model.host, prompt: Text("imap.example.com"))
                        TextField("Port", text: $model.port)
                    }
                }
                SecureField("App password", text: $model.password)
                    .accessibilityIdentifier("account.password")
                Text(passwordHelp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Test Connection") { Task { await model.testConnection() } }
                    .disabled(model.testState == .testing)
                    .accessibilityIdentifier("account.test")
                if let result = model.testResult {
                    Text(result)
                        .foregroundStyle(model.testSucceeded ? Color.green : (model.testState == .testing ? .secondary : .red))
                        .accessibilityIdentifier("account.testResult")
                }
            }
            if let error = model.saveError {
                Text(error).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onDone(false) }
                    .keyboardShortcut(.cancelAction)
                Button(isAdding ? "Add" : "Save") {
                    if model.save() { onDone(true) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
                .accessibilityIdentifier("account.save")
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var passwordHelp: String {
        switch model.provider {
        case .gmail, .yahoo:
            return "Not your normal password: a 16-letter app password made in your \(model.provider.displayName) account settings (see the README). It is saved in your Keychain."
        case .imap:
            return "Your provider's app password if it has them, otherwise your password. It is saved in your Keychain."
        }
    }
}
