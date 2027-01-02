// AttachmentTests.swift — opening and saving the files attached to an email.

import CoreServices
import MailReserveKit
import XCTest
@testable import MailReserve

@MainActor
final class AttachmentTests: XCTestCase {
    private let sandbox = TestSandbox()
    private var opener: RecordingOpener { sandbox.environment.opener as! RecordingOpener }

    /// The model with the invoice email open, and its two attachments: a text file and a script.
    private func openInvoice() async throws -> (BrowserModel, document: EmailAttachment, script: EmailAttachment) {
        sandbox.server.folders[0].messages.append(DemoMailServer.invoice)
        try sandbox.setUpAccountAndDestination()
        let coordinator = BackupCoordinator(environment: sandbox.environment)
        coordinator.start(.manual)
        await coordinator.waitUntilFinished()
        let model = BrowserModel(environment: sandbox.environment)
        await model.reload()
        model.selection = try XCTUnwrap(model.rows.first { $0.subject == "Your invoice" }?.id)
        await model.loadPreview()
        guard case .email(let email) = model.preview else { throw CocoaError(.featureUnsupported) }
        XCTAssertEqual(email.attachments.count, 2)
        return (model, email.attachments[0], email.attachments[1])
    }

    private func assertMarkedAsDownloaded(_ file: URL, line: UInt = #line) throws {
        // A new URL: the old one may remember earlier answers.
        let values = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.quarantinePropertiesKey])
        XCTAssertEqual(values.quarantineProperties?[kLSQuarantineAgentNameKey as String] as? String, "MailReserve", line: line)
    }

    func testOpeningUsesAMarkedTemporaryCopy() async throws {
        let (model, document, script) = try await openInvoice()
        XCTAssertEqual(document.name, "_invoice.txt")
        XCTAssertEqual(document.size, 9)
        await model.open(document)
        let copy = try XCTUnwrap(opener.opened.first)
        XCTAssertNil(model.attachmentProblem)
        XCTAssertEqual(copy.deletingLastPathComponent().deletingLastPathComponent().path, sandbox.environment.temporaryCopies.path)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "Total: 42")
        XCTAssertFalse(FileManager.default.isWritableFile(atPath: copy.path))
        try assertMarkedAsDownloaded(copy)

        XCTAssertFalse(script.canBeOpened)
        await model.open(script)
        XCTAssertEqual(opener.opened.count, 1, "a script is never opened")

        // What the app does when it starts and quits.
        try FileManager.default.removeItem(at: sandbox.environment.temporaryCopies)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testSaving() async throws {
        let (model, document, script) = try await openInvoice()
        await model.save(document)
        XCTAssertEqual(opener.suggestedNames, ["_invoice.txt"])
        XCTAssertNil(model.attachmentProblem, "cancelling isn't a problem")

        let file = sandbox.directory.appendingPathComponent("saved.command")
        try Data("something older".utf8).write(to: file)
        opener.saveLocation = file
        await model.save(script)
        XCTAssertNil(model.attachmentProblem)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "echo no")
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: file.path))
        try assertMarkedAsDownloaded(file)

        opener.saveLocation = sandbox.directory.appendingPathComponent("no such folder/a.txt")
        await model.save(document)
        XCTAssertTrue(model.attachmentProblem?.contains("couldn't be saved") ?? false)
    }

    func testNothingIsSavedIntoTheBackupFolder() async throws {
        let (model, document, _) = try await openInvoice()
        let link = sandbox.directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sandbox.archive)
        let email = try XCTUnwrap(FileManager.default.enumerator(at: sandbox.archive, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.pathExtension == "eml" })
        let before = try Data(contentsOf: email)
        for place in [email, sandbox.archive.appendingPathComponent("a.txt"), link.appendingPathComponent("a.txt")] {
            model.attachmentProblem = nil
            opener.saveLocation = place
            await model.save(document)
            XCTAssertTrue(model.attachmentProblem?.contains("outside your backup folder") ?? false, place.path)
        }
        XCTAssertEqual(try Data(contentsOf: email), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.archive.appendingPathComponent("a.txt").path))
    }
}
