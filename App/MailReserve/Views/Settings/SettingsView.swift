// SettingsView.swift — the Settings window: one tab per area. Accounts, Folders and Destination
// arrive in M2 PR 4 and Schedule in PR 5.

import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            HistoryView(environment: model.environment)
                .tabItem { Label("History", systemImage: "clock") }
        }
        .frame(minWidth: 620, minHeight: 420)
        .task { await model.refresh() }
    }
}
