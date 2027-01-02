// AttachmentNameTests.swift — names for attachments that come from strangers, and which may be opened.

import Foundation
import Testing
@testable import MailReserveKit

struct AttachmentNameTests {
    private func part(_ name: String?, type: String = "application/octet-stream") -> MIMEPart {
        MIMEPart(
            contentType: type, fileName: name, contentID: nil, children: [], disposition: "attachment",
            charset: nil, transferEncoding: nil, rawBody: Data()
        )
    }

    @Test(arguments: [
        ("Invoice 42.pdf", "Invoice 42.pdf"),
        ("Résumé.final.docx", "Résumé.final.docx"),
        ("../../Library/evil.pdf", "_.._Library_evil.pdf"),
        ("C:\\temp\\a.txt", "C__temp_a.txt"),
        (".hidden.pdf", "hidden.pdf"),
        ("invoice.exe. ", "invoice.exe"),
        ("invoice\u{202E}fdp.exe", "invoicefdp.exe"),
        ("line\nbreak\u{0}.pdf", "line_break_.pdf"),
        ("..", "Attachment"),
        ("", "Attachment"),
    ])
    func safeNames(name: String, expected: String) {
        #expect(part(name).safeFileName == expected)
    }

    @Test func namelessOnesGetTheirKind() {
        #expect(part(nil, type: "application/pdf").safeFileName == "Attachment.pdf")
        #expect(part(nil, type: "message/rfc822").safeFileName == "Attachment.eml")
        #expect(part("scan", type: "image/jpeg").safeFileName == "scan.jpg")
        #expect(part(nil).safeFileName == "Attachment")
        // The name decides, because that's what macOS goes by.
        #expect(part("run.command", type: "application/pdf").safeFileName == "run.command")
    }

    @Test func longNamesFitAndKeepTheirKind() {
        let name = part(String(repeating: "👨‍👩‍👧é", count: 200) + ".pdf").safeFileName
        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix(".pdf"))
        #expect(part("a." + String(repeating: "b", count: 500)).safeFileName.utf8.count <= 255)
    }

    @Test(arguments: ["a.pdf", "A.PDF", "b.docx", "c.jpeg", "d.ics", "e.mov"])
    func documentsCanBeOpened(name: String) {
        #expect(part(name).canBeOpened)
    }

    @Test(arguments: [
        "a.app", "a.command", "a.sh", "a.pkg", "a.dmg", "a.scpt", "a.terminal", "a.webloc", "a.fileloc", "a.inetloc", "a.py", "a.js",
        "a.exe", "a.html", "a.svg", "a.zip", "a.docm", "a.mobileconfig", "a.pdf.app", "a.pdf\u{200B}.command", "a", "a.unknown",
    ])
    func everythingElseCanOnlyBeSaved(name: String) {
        #expect(!part(name).canBeOpened)
    }
}
