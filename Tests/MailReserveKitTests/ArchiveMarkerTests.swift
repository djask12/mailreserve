// ArchiveMarkerTests.swift — archive identity and destination checks (NAS safety).

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("ArchiveMarker")
struct ArchiveMarkerTests {
    @Test("created once, then the same ID every time")
    func stableID() throws {
        let directory = try TemporaryDirectory()
        let first = try ArchiveMarker.openOrCreate(at: directory.url)
        let again = try ArchiveMarker.openOrCreate(at: directory.url)
        #expect(first.archiveID == again.archiveID)
        #expect(FileManager.default.fileExists(atPath: directory.url.appendingPathComponent(ArchiveMarker.fileName).path))
    }

    @Test("open only reads: nil for a folder that isn't an archive yet")
    func openReadOnly() throws {
        let directory = try TemporaryDirectory()
        #expect(try ArchiveMarker.open(at: directory.url) == nil)
        #expect(directory.relativeContents().isEmpty)
        let created = try ArchiveMarker.openOrCreate(at: directory.url)
        #expect(try ArchiveMarker.open(at: directory.url)?.archiveID == created.archiveID)
    }

    @Test("refuses an archive from a newer MailReserve")
    func newerFormat() throws {
        let directory = try TemporaryDirectory()
        let json = #"{"format": 9, "archiveID": "\#(UUID().uuidString)", "createdAt": "2026-01-01T00:00:00Z"}"#
        try Data(json.utf8).write(to: directory.url.appendingPathComponent(ArchiveMarker.fileName))
        #expect(throws: ArchiveMarker.MarkerError.newerFormat(9)) { try ArchiveMarker.openOrCreate(at: directory.url) }
    }

    @Test("the index lives in the Mac's support folder, keyed by archive ID")
    func indexLocation() {
        let id = UUID()
        let marker = ArchiveMarker(format: 1, archiveID: id, createdAt: Date())
        let url = marker.indexURL(supportDirectory: URL(fileURLWithPath: "/Users/me/Library/Application Support/MailReserve"))
        #expect(url.path == "/Users/me/Library/Application Support/MailReserve/archives/\(id.uuidString)/index.sqlite")
    }
}

@Suite("DestinationCheck")
struct DestinationCheckTests {
    @Test("an existing, writable folder is ready, and the probe file is cleaned up")
    func ready() throws {
        let directory = try TemporaryDirectory()
        #expect(DestinationCheck.check(directory.url) == .ready)
        #expect(directory.relativeContents().isEmpty)
    }

    @Test("a missing folder; under /Volumes it's probably an unmounted share")
    func missing() throws {
        let directory = try TemporaryDirectory()
        #expect(DestinationCheck.check(directory.url.appendingPathComponent("nope")) == .missing(volumeLikelyUnmounted: false))
        let nas = URL(fileURLWithPath: "/Volumes/MailReserveTestShare-\(UUID().uuidString)/MailReserve")
        #expect(DestinationCheck.check(nas) == .missing(volumeLikelyUnmounted: true))
        #expect(DestinationStatus.missing(volumeLikelyUnmounted: true).message.contains("mounted"))
    }

    @Test("a file is not a destination")
    func notDirectory() throws {
        let directory = try TemporaryDirectory()
        let file = directory.url.appendingPathComponent("file")
        try Data().write(to: file)
        #expect(DestinationCheck.check(file) == .notADirectory)
    }

    // Root (the Linux CI container) can write anywhere, so this only means something as a normal user.
    @Test("a read-only folder is not writable", .enabled(if: getuid() != 0))
    func readOnly() throws {
        let directory = try TemporaryDirectory()
        let locked = directory.url.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(DestinationCheck.check(locked) == .notWritable)
    }
}
