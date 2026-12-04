// DestinationView.swift — the Backup Folder tab: where the archive is, whether it's reachable, and
// choosing another folder with the standard Open panel.

import AppKit
import MailReserveKit
import SwiftUI

struct DestinationView: View {
    @State private var model: DestinationModel

    init(environment: AppEnvironment, onChange: @escaping @MainActor () -> Void) {
        _model = State(initialValue: DestinationModel(environment: environment, onChange: onChange))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Backups are saved as one .eml file per message in this folder: on this Mac, an external drive or a NAS.")
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.path ?? "Not chosen")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("destination.path")
                    Label(model.statusText, systemImage: model.status?.isReady == true ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(model.status?.isReady == true ? Color.secondary : Color.orange)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Button("Choose Folder...") { chooseFolder() }
                    .disabled(model.isWorking)
                Button("Show in Finder") {
                    if let path = model.path {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
                    }
                }
                .disabled(model.status?.isReady != true)
                if model.isWorking { ProgressView().controlSize(.small) }
            }
            Text("For a NAS, connect to the share first (Finder → Go → Connect to Server), then choose a folder on it. If the share isn't connected when a backup is due, the backup is skipped and tried again later. Choosing a different folder starts a new archive there; the old one is left as it is.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding()
        .task { await model.load() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose where MailReserve saves your mail."
        if let path = model.path {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await model.choose(folder) }
    }
}
