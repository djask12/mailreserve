// ExternalOpener.swift — hands things to other programs: an email to Mail, a link to the browser, a file
// to Finder, an attachment to its usual program. Also asks where to save one. Tests use one that only
// remembers what it was asked.

import AppKit

@MainActor
protocol ExternalOpener: Sendable {
    func openInMail(_ file: URL)
    func openLink(_ url: URL)
    func showInFinder(_ file: URL)
    /// Opens it with the program the user normally uses for this kind of file.
    func openFile(_ file: URL) async throws
    /// Shows the save dialog. nil when it was cancelled.
    func chooseSaveLocation(name: String) async -> URL?
}

struct SystemOpener: ExternalOpener {
    nonisolated init() {}

    func openInMail(_ file: URL) {
        if let mail = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") {
            NSWorkspace.shared.open([file], withApplicationAt: mail, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(file)
        }
    }

    func openLink(_ url: URL) { NSWorkspace.shared.open(url) }
    func showInFinder(_ file: URL) { NSWorkspace.shared.activateFileViewerSelecting([file]) }

    func openFile(_ file: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.open(file, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func chooseSaveLocation(name: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        return await panel.begin() == .OK ? panel.url : nil
    }
}

final class RecordingOpener: ExternalOpener {
    private(set) var inMail: [URL] = []
    private(set) var links: [URL] = []
    private(set) var inFinder: [URL] = []
    private(set) var opened: [URL] = []
    /// What the save dialog answers, and the names it suggested.
    var saveLocation: URL?
    private(set) var suggestedNames: [String] = []

    nonisolated init() {}

    func openInMail(_ file: URL) { inMail.append(file) }
    func openLink(_ url: URL) { links.append(url) }
    func showInFinder(_ file: URL) { inFinder.append(file) }
    func openFile(_ file: URL) async throws { opened.append(file) }

    func chooseSaveLocation(name: String) async -> URL? {
        suggestedNames.append(name)
        return saveLocation
    }
}
