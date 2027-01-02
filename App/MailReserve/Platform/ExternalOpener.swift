// ExternalOpener.swift — hands things to other programs: an email to Mail, a link to the browser, a file
// to Finder. Tests use one that only remembers what it was asked.

import AppKit

@MainActor
protocol ExternalOpener: Sendable {
    func openInMail(_ file: URL)
    func openLink(_ url: URL)
    func showInFinder(_ file: URL)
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
}

final class RecordingOpener: ExternalOpener {
    private(set) var inMail: [URL] = []
    private(set) var links: [URL] = []
    private(set) var inFinder: [URL] = []

    nonisolated init() {}

    func openInMail(_ file: URL) { inMail.append(file) }
    func openLink(_ url: URL) { links.append(url) }
    func showInFinder(_ file: URL) { inFinder.append(file) }
}
