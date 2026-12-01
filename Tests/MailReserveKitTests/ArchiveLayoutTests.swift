// ArchiveLayoutTests.swift — file-name sanitising and where messages go in the archive.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("FileNameSanitizer")
struct FileNameSanitizerTests {
    @Test("subject slugs", arguments: [
        ("Your receipt", "Your-receipt"),
        ("Re: Fwd: Invoice #42 / Q3?", "Re-Fwd-Invoice-#42-Q3"),
        ("snake_case_subject", "snake-case-subject"),
        ("  ...leading dots and spaces...  ", "leading-dots-and-spaces"),
        ("tabs\tand\nnewlines", "tabs-and-newlines"),
        ("Héllo wörld ✓", "Héllo-wörld-✓"),
        ("", "no-subject"),
        ("???", "no-subject"),
    ])
    func slugs(_ input: String, _ expected: String) {
        #expect(FileNameSanitizer.slug(input) == expected)
    }

    @Test("missing subject")
    func nilSubject() {
        #expect(FileNameSanitizer.slug(nil) == "no-subject")
    }

    @Test("long subjects stop at 60 characters and 120 bytes")
    func limits() {
        #expect(FileNameSanitizer.slug(String(repeating: "a", count: 500)).count == 60)
        let emoji = FileNameSanitizer.slug(String(repeating: "😀", count: 100))
        #expect(emoji.utf8.count <= 120)
        #expect(emoji.count == 30)
    }

    @Test("decomposed and precomposed accents give the same name")
    func normalization() {
        #expect(FileNameSanitizer.slug("Cafe\u{0301}") == FileNameSanitizer.slug("Caf\u{00E9}"))
    }

    @Test("folder components keep spaces and never come out empty", arguments: [
        ("2025 Mail", "2025 Mail"),
        ("Work: Clients", "Work_ Clients"),
        ("a/b", "a_b"),
        ("..", "_"),
        ("   ", "_"),
        ("Trailing dot.", "Trailing dot"),
    ])
    func components(_ input: String, _ expected: String) {
        #expect(FileNameSanitizer.pathComponent(input) == expected)
    }
}

@Suite("ArchiveLayout")
struct ArchiveLayoutTests {
    let layout = ArchiveLayout(root: URL(fileURLWithPath: "/Volumes/Mail/MailReserve"))

    @Test("path: account, folder tree, UTC year/month, date_slug_id8.eml")
    func messagePath() {
        // 2025-02-28 23:30 UTC; in US time zones this is still the 28th, in Asia already March.
        let date = Date(timeIntervalSince1970: 1_740_785_400)
        let identity = MessageIdentity.messageID("x@example.com")
        let url = layout.messageURL(email: "Me@Yahoo.com", folderPath: ["2025 Mail", "Q1"], internalDate: date,
                                    subject: "Your receipt", identity: identity)
        #expect(url.path == "/Volumes/Mail/MailReserve/me@yahoo.com/2025 Mail/Q1/2025/02/2025-02-28_Your-receipt_\(identity.shortHash).eml")
        #expect(layout.relativePath(of: url) == "me@yahoo.com/2025 Mail/Q1/2025/02/2025-02-28_Your-receipt_\(identity.shortHash).eml")
    }

    @Test("Gmail messages all go under All Mail")
    func gmail() {
        let url = layout.messageURL(email: "me@gmail.com", folderPath: ArchiveLayout.gmailFolderPath,
                                    internalDate: Date(timeIntervalSince1970: 0), subject: nil, identity: .gmail(1))
        #expect(url.path.hasPrefix("/Volumes/Mail/MailReserve/me@gmail.com/All Mail/1970/01/1970-01-01_no-subject_"))
    }

    @Test("the same message always gets the same path")
    func deterministic() {
        let make = {
            layout.messageURL(email: "a@b.com", folderPath: ["INBOX"], internalDate: Date(timeIntervalSince1970: 1_700_000_000),
                              subject: "Hi", identity: .gmail(7))
        }
        #expect(make() == make())
    }

    @Test("paths outside the root are returned unchanged")
    func outsideRoot() {
        #expect(layout.relativePath(of: URL(fileURLWithPath: "/tmp/x.eml")) == "/tmp/x.eml")
    }
}
