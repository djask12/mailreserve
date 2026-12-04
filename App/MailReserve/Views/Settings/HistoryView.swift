// HistoryView.swift — recent backups (newest first, with any errors) and the scheduler's activity
// log, in the Settings window.

import MailReserveKit
import SwiftUI

struct HistoryView: View {
    @State private var history: HistoryModel

    init(environment: AppEnvironment) {
        _history = State(initialValue: HistoryModel(environment: environment))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent backups").font(.headline)
                Spacer()
                Button("Refresh") { Task { await history.load() } }
                    .disabled(history.isLoading)
            }
            if let note = history.note {
                Text(note)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("history.note")
            } else {
                List(history.runs, id: \.run.id) { summary in
                    RunRow(summary: summary)
                }
                .frame(minHeight: 160)
            }

            Text("Scheduler activity").font(.headline)
            if history.activity.isEmpty {
                Text("Nothing yet. Skipped and scheduled backups are listed here.")
                    .foregroundStyle(.secondary)
            } else {
                List(history.activity, id: \.self) { line in
                    Text(line).font(.system(.caption, design: .monospaced))
                }
                .frame(minHeight: 100)
            }
        }
        .padding()
        .task { await history.load() }
    }
}

private struct RunRow: View {
    let summary: RunSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(Formatting.full(summary.run.startedAt))
                Text(summary.run.status.displayName)
                    .foregroundStyle(summary.run.status == .succeeded ? Color.secondary : Color.orange)
                Spacer()
                Text("\(summary.run.messagesAdded.formatted()) new")
            }
            ForEach(summary.errors, id: \.id) { error in
                Text(error.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
