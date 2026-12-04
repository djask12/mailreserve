// SettingsView.swift — the Settings window: one tab per area. Schedule arrives in M2 PR 5.

import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            AccountsView(environment: model.environment, onChange: menuNeedsRefresh)
                .tabItem { Label("Accounts", systemImage: "person.crop.circle") }
            FoldersView(environment: model.environment, onChange: menuNeedsRefresh)
                .tabItem { Label("Folders", systemImage: "folder") }
            DestinationView(environment: model.environment, onChange: menuNeedsRefresh)
                .tabItem { Label("Backup Folder", systemImage: "externaldrive") }
            HistoryView(environment: model.environment)
                .tabItem { Label("History", systemImage: "clock") }
        }
        .frame(minWidth: 620, minHeight: 420)
        .task { await model.refresh() }
    }

    /// A setting changed: update the menu (setup hints, last backup).
    private func menuNeedsRefresh() {
        Task { await model.refresh() }
    }
}
