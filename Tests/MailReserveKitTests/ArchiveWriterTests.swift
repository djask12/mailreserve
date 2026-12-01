// ArchiveWriterTests.swift — the crash-safety contract: no half-written .eml, never overwrite,
// adopt a finished file left by an interrupted run.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("ArchiveWriter")
struct ArchiveWriterTests {
    let writer = ArchiveWriter()

    func target(_ directory: TemporaryDirectory) -> URL {
        directory.url.appendingPathComponent("acct/INBOX/2025/01/2025-01-02_Hi_abcd1234.eml")
    }

    @Test("streams chunks into a .partial, then renames on commit")
    func writeAndCommit() throws {
        let directory = try TemporaryDirectory()
        let pending = try writer.begin(at: target(directory))
        try pending.append(Data("Subject: Hi\r\n".utf8))
        #expect(FileManager.default.fileExists(atPath: pending.partialURL.path))
        #expect(!FileManager.default.fileExists(atPath: target(directory).path))
        try pending.append(Data("\r\nbody".utf8))

        let result = try pending.commit(expectedSize: 19)
        #expect(result == .written(target(directory)))
        #expect(try Data(contentsOf: target(directory)) == Data("Subject: Hi\r\n\r\nbody".utf8))
        #expect(!FileManager.default.fileExists(atPath: pending.partialURL.path))
    }

    @Test("a size mismatch saves nothing")
    func sizeMismatch() throws {
        let directory = try TemporaryDirectory()
        let pending = try writer.begin(at: target(directory))
        try pending.append(Data("short".utf8))
        #expect(throws: ArchiveWriterError.sizeMismatch(expected: 100, written: 5)) { try pending.commit(expectedSize: 100) }
        #expect(directory.relativeContents().allSatisfy { !$0.hasSuffix(".eml") && !$0.hasSuffix(".partial") })
    }

    @Test("an existing file of the same size is adopted, not duplicated (crash after rename)")
    func adopt() throws {
        let directory = try TemporaryDirectory()
        let first = try writer.begin(at: target(directory))
        try first.append(Data("same bytes".utf8))
        _ = try first.commit()

        let second = try writer.begin(at: target(directory))
        try second.append(Data("same bytes".utf8))
        #expect(try second.commit() == .adoptedExisting(target(directory)))
        #expect(directory.relativeContents().filter { $0.hasSuffix(".eml") } == ["acct/INBOX/2025/01/2025-01-02_Hi_abcd1234.eml"])
    }

    @Test("a different file with the same name is never overwritten: suffix -2, -3")
    func suffix() throws {
        let directory = try TemporaryDirectory()
        for body in ["one", "second", "third!!"] {
            let pending = try writer.begin(at: target(directory))
            try pending.append(Data(body.utf8))
            _ = try pending.commit()
        }
        let names = directory.relativeContents().filter { $0.hasSuffix(".eml") }.map { ($0 as NSString).lastPathComponent }
        #expect(names == ["2025-01-02_Hi_abcd1234-2.eml", "2025-01-02_Hi_abcd1234-3.eml", "2025-01-02_Hi_abcd1234.eml"])
        #expect(try String(contentsOf: target(directory), encoding: .utf8) == "one")
    }

    @Test("discard, or dropping an uncommitted file, leaves nothing behind")
    func discard() throws {
        let directory = try TemporaryDirectory()
        let pending = try writer.begin(at: target(directory))
        try pending.append(Data("x".utf8))
        pending.discard()
        do {
            let dropped = try writer.begin(at: target(directory).deletingLastPathComponent().appendingPathComponent("b.eml"))
            try dropped.append(Data("y".utf8))
        }
        #expect(directory.relativeContents().allSatisfy { !$0.hasSuffix(".partial") && !$0.hasSuffix(".eml") })
    }

    @Test("stale .partial files are removed; finished .eml files are never touched")
    func staleCleanup() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.url.appendingPathComponent("acct/INBOX/2025/01")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: folder.appendingPathComponent("a.eml"))
        try Data("crash".utf8).write(to: folder.appendingPathComponent("b.eml.partial"))
        try Data("other".utf8).write(to: folder.appendingPathComponent("notes.partial"))

        #expect(writer.removeStalePartials(under: directory.url) == 1)
        #expect(directory.relativeContents().filter { $0.contains(".") } == ["acct/INBOX/2025/01/a.eml", "acct/INBOX/2025/01/notes.partial"])
        #expect(writer.removeStalePartials(under: directory.url.appendingPathComponent("missing")) == 0)
    }
}
