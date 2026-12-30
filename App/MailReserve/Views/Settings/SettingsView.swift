// SettingsView.swift — the Settings window: one tab per area.

import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            AccountsView(environment: model.environment, folderLists: model.folderLists, onChange: menuNeedsRefresh)
                .tabItem { Label("Accounts", systemImage: "person.crop.circle") }
            FoldersView(environment: model.environment, cache: model.folderLists, onChange: menuNeedsRefresh)
                .tabItem { Label("Folders", systemImage: "folder") }
            DestinationView(environment: model.environment, onChange: menuNeedsRefresh)
                .tabItem { Label("Backup Folder", systemImage: "externaldrive") }
            ScheduleView(environment: model.environment, onChange: menuNeedsRefresh)
                .tabItem { Label("Schedule", systemImage: "calendar.badge.clock") }
            SummaryView(environment: model.environment, coordinator: model.coordinator)
                .tabItem { Label("Summary", systemImage: "chart.bar") }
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
