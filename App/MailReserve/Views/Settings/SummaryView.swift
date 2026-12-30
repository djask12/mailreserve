// SummaryView.swift — the Summary tab: totals across all accounts, each account with its folders and
// whether they match the server, and a chart of emails per year.

import MailReserveKit
import SwiftUI

struct SummaryView: View {
    let coordinator: BackupCoordinator
    @State private var model: SummaryModel

    init(environment: AppEnvironment, coordinator: BackupCoordinator) {
        self.coordinator = coordinator
        _model = State(initialValue: SummaryModel(environment: environment))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Backed up").font(.headline)
                if coordinator.isRunning {
                    Text("A backup is running. The numbers update when it finishes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { Task { await model.load() } }
                    .disabled(model.isLoading)
            }
            if let summary = model.summary {
                ScrollView {
                    SummaryContent(summary: summary)
                }
            } else if let note = model.note {
                Text(note)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("summary.note")
                Spacer()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding()
        // Runs when the tab appears, and again each time a backup finishes.
        .task(id: coordinator.lastFinished?.finishedAt) { await model.load() }
    }
}

/// Everything below the title, separate from loading so it can be shown with any numbers.
struct SummaryContent: View {
    let summary: ArchiveSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                Tile(value: summary.messages.formatted(), label: summary.messages == 1 ? "email" : "emails")
                    .accessibilityIdentifier("summary.total")
                Tile(value: SummaryModel.size(summary.bytes), label: "of email")
                    .help("The emails' own size. The disk may use a little more.")
                Tile(value: summary.freeBytes.map(SummaryModel.size) ?? "Unknown", label: "free on the backup drive")
                Tile(value: summary.deletedOnServer.formatted(), label: "deleted on the server, kept here")
                    .help("Emails that were deleted from the server after they were backed up. MailReserve keeps them.")
            }
            if let run = summary.lastRun {
                Text("Last backup \(Formatting.relative(run.startedAt)): \(run.status.displayName), \(run.messagesAdded.formatted()) new")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Accounts").font(.headline)
                ForEach(summary.accounts) { AccountSection(account: $0) }
            }

            if !summary.years.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Emails by year received").font(.headline)
                    YearChart(years: summary.years)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 12)  // keeps numbers clear of the scroll bar
    }
}

private struct Tile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct AccountSection: View {
    let account: AccountSummary
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                ForEach(account.folders) { folder in
                    GridRow {
                        Text(folder.name).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(folder.messages.formatted()).monospacedDigit().gridColumnAlignment(.trailing)
                        CheckLabel(check: folder.serverCheck).help(SummaryModel.explain(folder))
                    }
                }
            }
            .font(.callout)
            .padding(.vertical, 6)
            .padding(.leading, 12)  // lines up under the account's name
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.id).lineLimit(1).truncationMode(.middle)
                    Text(SummaryModel.details(account)).font(.caption).foregroundStyle(.secondary)
                    if !account.isBackedUp {
                        Text("Removed from MailReserve. Its mail is still in the backup folder.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(SummaryModel.emails(account.messages)).monospacedDigit()
                    CheckLabel(check: account.serverCheck).font(.caption)
                }
            }
        }
    }
}

private struct CheckLabel: View {
    let check: ServerCheck

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: SummaryModel.symbol(check)).foregroundStyle(color)
            Text(SummaryModel.describe(check)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch check {
        case .matches: return .green
        case .missing, .serverMayHideMail: return .orange
        case .notChecked, .moreThanServer: return .secondary
        }
    }
}

/// One bar per year, each labeled with its count and size, so no axis or legend is needed.
private struct YearChart: View {
    let years: [ArchiveSummary.Year]
    /// Kept free to the right of the longest bar for its label.
    private let labelWidth: CGFloat = 140

    var body: some View {
        let most = max(1, years.map(\.messages).max() ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(years) { year in
                HStack(spacing: 8) {
                    Text(String(year.year)).monospacedDigit().frame(width: 36, alignment: .leading)
                    GeometryReader { row in
                        HStack(spacing: 6) {
                            UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                                .fill(Color.accentColor)
                                .frame(width: max(0, row.size.width - labelWidth) * CGFloat(year.messages) / CGFloat(most), height: 12)
                            Text(year.messages == 0 ? "0" : "\(year.messages.formatted()) · \(SummaryModel.size(year.bytes))")
                                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                .font(.caption)
                .frame(height: 16)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(year.year))
                .accessibilityValue("\(SummaryModel.emails(year.messages)), \(SummaryModel.size(year.bytes))")
            }
        }
    }
}
