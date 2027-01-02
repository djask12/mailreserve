// BrowserModelTests.swift — the main window's state: mailboxes, pages of emails, the preview, opening a
// copy in Mail, and what it says when there's nothing to show.

import AppKit
import MailReserveKit
import WebKit
import XCTest
@testable import MailReserve

@MainActor
final class BrowserModelTests: XCTestCase {
    private func backedUp(_ count: Int = 3) async throws -> (TestSandbox, BrowserModel) {
        let sandbox = TestSandbox(inboxCount: count)
        try sandbox.setUpAccountAndDestination()
        try await backUp(sandbox)
        return (sandbox, BrowserModel(environment: sandbox.environment))
    }

    private func backUp(_ sandbox: TestSandbox) async throws {
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
    }

    private let inbox = Mailbox.folder(account: TestSandbox.email, name: "INBOX")

    func testBrowsing() async throws {
        let (sandbox, model) = try await backedUp()
        defer { withExtendedLifetime(sandbox) {} }  // its folder is deleted with it
        await model.reload()
        XCTAssertNil(model.note)
        XCTAssertEqual(model.accounts.first?.folders.map(\.name), ["INBOX", "Sent"])
        XCTAssertEqual(model.total, 4, "starts with all accounts")

        model.mailbox = inbox
        await model.loadMailbox()
        XCTAssertEqual(model.rows.count, 3)

        let row = try XCTUnwrap(model.rows.first)
        model.selection = row.id
        await model.loadPreview()
        guard case .email(let email) = model.preview else { return XCTFail("\(model.preview)") }
        XCTAssertEqual(email.record, row)
        XCTAssertTrue(email.page.contains("This is demo message"))

        // Another mailbox: the old selection goes, and the preview with it.
        model.mailbox = .everything
        await model.loadMailbox()
        XCTAssertNil(model.selection)
        await model.loadPreview()
        guard case .nothing = model.preview else { return XCTFail("\(model.preview)") }
    }

    func testPaging() async throws {
        let count = BrowserModel.pageSize + 50
        let (sandbox, model) = try await backedUp(count)
        model.mailbox = inbox
        await model.reload()
        XCTAssertEqual(model.rows.count, BrowserModel.pageSize)
        XCTAssertEqual(model.total, count)
        await model.loadMore(after: model.rows[0])
        XCTAssertEqual(model.rows.count, BrowserModel.pageSize, "not near the end")
        await model.loadMore(after: model.rows[BrowserModel.pageSize - 1])
        XCTAssertEqual(Set(model.rows.map(\.id)).count, count, "every email once")

        // After a backup: the new mail is there, and the list and selection stay where they were.
        model.selection = model.rows[10].id
        sandbox.server.folders[0].messages.append(DemoMailServer.message(number: 5000))
        try await backUp(sandbox)
        await model.reload()
        XCTAssertEqual(model.total, count + 1)
        XCTAssertEqual(model.rows.count, count)
        XCTAssertNotNil(model.selection)
    }

    func testOpenInMailUsesACopy() async throws {
        let (sandbox, model) = try await backedUp()
        await model.reload()
        let id = try XCTUnwrap(model.rows.first?.id)
        await model.openInMail(id)
        let opener = sandbox.environment.opener as! RecordingOpener
        let copy = try XCTUnwrap(opener.inMail.first)
        XCTAssertTrue(copy.path.hasPrefix(sandbox.environment.temporaryCopies.path))
        model.showInFinder(id)
        let original = try XCTUnwrap(opener.inFinder.first)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))

        try FileManager.default.removeItem(at: original)
        await model.openInMail(id)
        XCTAssertTrue(model.openProblem?.contains("missing") ?? false)
        model.selection = id
        await model.loadPreview()
        guard case .problem(let problem) = model.preview else { return XCTFail("\(model.preview)") }
        XCTAssertTrue(problem.contains("missing"))
    }

    func testNothingToShow() async throws {
        let sandbox = TestSandbox()
        let model = BrowserModel(environment: sandbox.environment)
        await model.reload()
        XCTAssertTrue(model.note?.hasPrefix("No backup folder chosen") ?? false)
        try sandbox.setUpAccountAndDestination()
        await model.reload()
        XCTAssertTrue(model.note?.hasPrefix("No backups yet") ?? false)
        try await backUp(sandbox)
        await model.reload()
        XCTAssertNil(model.note)
        try sandbox.useUnmountedDestination()
        await model.reload()
        XCTAssertTrue(model.note?.contains("mounted") ?? false)
        XCTAssertTrue(model.rows.isEmpty)
    }

    func testWording() {
        XCTAssertEqual(MessageText.senderName("\"Ann Lee\" <ann@example.com>"), "Ann Lee")
        XCTAssertEqual(MessageText.senderName("<ann@example.com>"), "ann@example.com")
        XCTAssertEqual(MessageText.senderName("ann@example.com"), "ann@example.com")
        XCTAssertEqual(MessageText.senderName(nil), "(no sender)")
        XCTAssertEqual(MessageText.subject("  "), "(no subject)")
    }

    /// The list once ignored clicks, because its rows were tagged with an optional number.
    func testSelectingAFolderAndARowOpensTheEmail() async throws {
        let (sandbox, _) = try await backedUp()
        let before = NSApp.activationPolicy()
        let controller = MainWindowController(model: AppModel(environment: sandbox.environment))
        controller.show()
        defer {
            controller.window?.close()
            NSApp.setActivationPolicy(before)
        }
        func views<V: NSView>(_ type: V.Type) -> [V] {
            func search(_ view: NSView) -> [V] { (view as? V).map { [$0] } ?? view.subviews.flatMap(search) }
            return controller.window?.contentView.map(search) ?? []
        }
        func wait(until isDone: () -> Bool) async throws {
            for _ in 0..<100 where !isDone() { try await Task.sleep(for: .milliseconds(100)) }
        }
        func table(rows: Int) -> NSTableView? { views(NSTableView.self).first { $0.numberOfRows == rows } }
        // All four emails; the sidebar has All Accounts, the account, All Mail, INBOX and Sent.
        try await wait(until: { table(rows: 4) != nil && table(rows: 5) != nil })
        try XCTUnwrap(table(rows: 5)).selectRowIndexes([4], byExtendingSelection: false)
        try await wait(until: { table(rows: 1) != nil })
        try XCTUnwrap(table(rows: 1), "Sent has one email").selectRowIndexes([0], byExtendingSelection: false)
        try await wait(until: { !views(WKWebView.self).isEmpty })
        let web = try XCTUnwrap(views(WKWebView.self).first)
        var text = ""
        for _ in 0..<100 where text.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            text = try await web.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String ?? ""
        }
        XCTAssertEqual(text, "This is demo message 1000.\n")
        XCTAssertGreaterThan(web.frame.height, 300, "and there's room to read it")
    }

    func testDockIconOnlyWhileTheWindowIsOpen() {
        let before = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(before) }
        let controller = MainWindowController(model: AppModel(environment: TestSandbox().environment))
        controller.show()
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        let window = controller.window
        controller.show()
        XCTAssertTrue(controller.window === window, "one window, not two")
        window?.close()
        XCTAssertNil(controller.window)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
    }
}
