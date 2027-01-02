// ArchiveBrowserTests.swift — what the main window lists: accounts, folders, labels, pages of emails,
// and reading one.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("Browsing the archive")
struct ArchiveBrowserTests {
    private func browser(_ f: SearchFixture) throws -> ArchiveBrowser {
        guard case .ready(let browser) = try ArchiveBrowser.open(config: AppConfig(destination: f.root.path), supportDirectory: f.support) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return browser
    }

    @Test("accounts list folders and labels with counts; All Mail is the account itself")
    func accounts() throws {
        let f = try SearchFixture()
        try f.index.saveFolder(FolderState(accountID: "me@gmail.com", name: "[Gmail]/All Mail", role: "\\All"))
        try f.index.saveFolder(FolderState(accountID: "me@yahoo.com", name: "Empty"))
        try f.add("a", account: "me@gmail.com", folder: "[Gmail]/All Mail", labels: ["\\Inbox", "Receipts"])
        try f.add("b", account: "me@gmail.com", folder: "[Gmail]/All Mail", labels: ["Receipts"])
        try f.add("c", folder: "Folder 10")
        try f.add("d", folder: "Folder 9")

        let accounts = try browser(f).accounts()
        #expect(accounts.map(\.id) == ["me@gmail.com", "me@yahoo.com"])
        #expect(accounts[0].messages == 2 && accounts[0].folders.isEmpty)
        #expect(accounts[0].labels == [
            .init(mailbox: .label(account: "me@gmail.com", name: "\\Inbox"), name: "Inbox", messages: 1),
            .init(mailbox: .label(account: "me@gmail.com", name: "Receipts"), name: "Receipts", messages: 2),
        ])
        #expect(accounts[1].folders.map(\.name) == ["Folder 9", "Folder 10"])
    }

    @Test("each mailbox lists its emails newest first, including ones deleted from it on the server")
    func lists() throws {
        let f = try SearchFixture()
        let old = try f.add("old", date: "2024-01-01")
        let new = try f.add("new", date: "2025-01-01")
        let other = try f.add("other", date: "2024-06-01", folder: "Other")
        let gmail = try f.add("g", date: "2023-01-01", account: "me@gmail.com", folder: "All", labels: ["L"])
        let inbox = try #require(try f.index.folder(accountID: "me@yahoo.com", name: "INBOX")?.id)
        // A second copy of the same email in the folder, and one that's deleted on the server.
        try f.index.linkMessage(new, folderID: inbox, uid: 900)
        try f.index.unlinkUIDs([1], folderID: inbox)
        try f.index.flagDeletedOnServer(accountID: "me@yahoo.com")

        let browser = try browser(f)
        #expect(try browser.messageIDs(in: .everything) == [new, other, old, gmail])
        #expect(try browser.messageIDs(in: .account("me@yahoo.com")) == [new, other, old])
        #expect(try browser.messageIDs(in: .folder(account: "me@yahoo.com", name: "INBOX")) == [new, old])
        #expect(try browser.messageIDs(in: .folder(account: "me@gmail.com", name: "INBOX")) == [])
        #expect(try browser.messageIDs(in: .label(account: "me@gmail.com", name: "L")) == [gmail])
        #expect(try browser.messageIDs(in: .label(account: "me@yahoo.com", name: "L")) == [])
        #expect(try browser.accounts().last?.folders.first?.messages == 2, "the count agrees with the list")
        let page = try browser.messages([old, 12_345, new])
        #expect(page.map(\.id) == [old, new] && page.map(\.deletedOnServer) == [true, false])
    }

    @Test("reading and copying an email; clear errors when the file or the whole archive is missing")
    func reading() throws {
        let f = try SearchFixture()
        try f.add("Hello there", subject: "Hi")
        let browser = try browser(f)
        let message = try #require(try browser.messages(browser.messageIDs(in: .everything)).first)
        #expect(try browser.read(message).plainText == "Hello there")

        let temporary = f.home.url.appendingPathComponent("copies")
        let copy = try browser.copy(message, into: temporary)
        #expect(copy.lastPathComponent == browser.fileURL(message).lastPathComponent)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: browser.fileURL(message)))

        try FileManager.default.removeItem(at: browser.fileURL(message))
        #expect(throws: ArchiveBrowser.MessageError.fileMissing(message.path)) { try browser.read(message) }
        #expect(throws: ArchiveBrowser.MessageError.fileMissing(message.path)) { try browser.copy(message, into: temporary) }
        try FileManager.default.createDirectory(at: browser.fileURL(message), withIntermediateDirectories: true)
        #expect(throws: ArchiveBrowser.MessageError.self) { try browser.read(message) }
        try FileManager.default.removeItem(at: f.root)
        #expect(throws: ArchiveBrowser.MessageError.archiveUnavailable) { try browser.read(message) }
        for error in [ArchiveBrowser.MessageError.archiveUnavailable, .fileMissing("x"), .unreadable("x")] { #expect(!error.description.isEmpty) }
    }

    @Test("says why there's nothing to show")
    func nothing() throws {
        let f = try SearchFixture()
        func open(_ destination: String?) throws -> String {
            switch try ArchiveBrowser.open(config: AppConfig(destination: destination), supportDirectory: f.support) {
            case .noDestination: return "no destination"
            case .destinationUnavailable: return "unavailable"
            case .noBackups: return "no backups"
            case .ready: return "ready"
            }
        }
        #expect(try open(nil) == "no destination")
        #expect(try open("/Volumes/nope-\(UUID().uuidString)") == "unavailable")
        #expect(try open(f.root.path) == "no backups", "an index without emails")
        #expect(try open(f.support.path) == "no backups", "a folder that isn't an archive")
    }
}
