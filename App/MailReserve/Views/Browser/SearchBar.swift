// SearchBar.swift — the top of the email list: the search box, the filters, and a small button for each
// filter that's on.

import MailReserveKit
import SwiftUI

struct SearchBar: View {
    @Bindable var model: BrowserModel
    @State private var isShowingFilters = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                box
                Button { isShowingFilters.toggle() } label: {
                    Image(systemName: model.filters.chips.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Filters")
                .accessibilityLabel("Filters")
                .accessibilityIdentifier("search.filters")
                .popover(isPresented: $isShowingFilters, arrowEdge: .bottom) { FilterForm(filters: $model.filters) }
            }
            if !model.chips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) { ForEach(model.chips, id: \.self, content: chip) }
                }
            }
            if model.filters.hasText {
                Picker("Sort by", selection: $model.filters.sort) {
                    Text("Newest First").tag(SearchQuery.Sort.newestFirst)
                    Text("Best Match").tag(SearchQuery.Sort.bestMatch)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            }
        }
        .padding(8)
        .background(.bar)
        // Command-F, like everywhere else.
        .background { Button("Find") { isFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
        .onChange(of: model.filters) { Task { await model.loadList() } }
    }

    private var box: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $model.filters.text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onExitCommand { model.filters.text = "" }
                .accessibilityIdentifier("search.text")
            if !model.filters.text.isEmpty {
                Button { model.filters.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private func chip(_ chip: SearchFilters.Chip) -> some View {
        Button { model.remove(chip) } label: {
            HStack(spacing: 3) {
                Text(model.title(of: chip)).lineLimit(1)
                Image(systemName: "xmark").imageScale(.small)
            }
            .font(.caption)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.tint.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Remove this filter")
        .accessibilityLabel("Remove filter \(model.title(of: chip))")
        .accessibilityIdentifier("search.chip.\(chip)")
    }
}

private struct FilterForm: View {
    @Binding var filters: SearchFilters

    var body: some View {
        Form {
            TextField("From", text: $filters.sender, prompt: Text("Name or address"))
                .accessibilityIdentifier("filter.sender")
            day("Since", $filters.since)
            day("Until", $filters.until)
            Toggle("Has attachment", isOn: $filters.onlyWithAttachment)
                .accessibilityIdentifier("filter.attachment")
        }
        .padding()
        .frame(width: 300)
    }

    /// A date that can be off.
    private func day(_ name: String, _ date: Binding<Date?>) -> some View {
        HStack {
            Toggle(name, isOn: Binding(get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? Date() : nil }))
            if let value = date.wrappedValue {
                DatePicker(name, selection: Binding(get: { value }, set: { date.wrappedValue = $0 }), displayedComponents: .date).labelsHidden()
            }
        }
    }
}
