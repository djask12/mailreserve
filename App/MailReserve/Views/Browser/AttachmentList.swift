// AttachmentList.swift — the files attached to the open email, above its text.

import SwiftUI

struct AttachmentList: View {
    let model: BrowserModel
    let attachments: [EmailAttachment]

    private static let rowHeight: CGFloat = 30
    /// With more than this many, the list scrolls, so the email keeps its room.
    private static let visibleRows = 4

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(attachments) { row($0).frame(height: Self.rowHeight) }
            }
        }
        .frame(height: CGFloat(min(attachments.count, Self.visibleRows)) * Self.rowHeight)
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func row(_ attachment: EmailAttachment) -> some View {
        HStack {
            Image(systemName: "paperclip").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(attachment.name).lineLimit(1).truncationMode(.middle).help(attachment.name)
                .accessibilityIdentifier("attachment.name")
            Text(attachment.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).fixedSize()
            Spacer()
            Button("Open") { Task { await model.open(attachment) } }
                .disabled(!attachment.canBeOpened)
                .help(attachment.canBeOpened ? "Opens a copy" : "This kind of file could be harmful, so it can only be saved")
                .accessibilityIdentifier("attachment.open")
            Button("Save…") { Task { await model.save(attachment) } }
                .accessibilityIdentifier("attachment.save")
        }
        .font(.callout)
        .controlSize(.small)
    }
}
