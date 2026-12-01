// FolderSurveyTests.swift — counting messages per folder without downloading.

import Foundation
import MailReserveTestSupport
import Testing
@testable import MailReserveKit

@Suite("FolderSurvey")
struct FolderSurveyTests {
    @Test("counts every selectable folder and downloads nothing")
    func counts() async throws {
        let server = FakeMailServer()
        server.addFolder("INBOX")
        server.addFolder("Parent", attributes: ["\\Noselect"])
        server.addFolder("Parent/Child")
        for n in 1...3 { server.append(FakeMailServer.message("m\(n)@x"), to: "INBOX") }

        let lines = try await FakeIMAPService(server: server).withSession { try await FolderSurvey.run(session: $0) }
        #expect(lines.map(\.folder) == ["INBOX", "Parent/Child"])
        #expect(lines.map(\.exists) == [3, 0])
        #expect(lines.allSatisfy { $0.concern == nil })
        #expect(server.downloadedUIDs.isEmpty)
    }

    @Test("a folder that fails is recorded and the rest still counted")
    func refused() async throws {
        let server = FakeMailServer()
        server.addFolder("INBOX")
        let lines = try await FolderSurvey.run(session: RefusingSession(server: server, refuse: "Ghost"))
        #expect(lines.map(\.folder) == ["INBOX", "Ghost"])
        #expect(lines[1].exists == nil)
        #expect(lines[1].concern?.contains("couldn't open") == true)
    }

    @Test("throttling stops the survey")
    func throttled() async throws {
        let server = FakeMailServer()
        server.addFolder("INBOX")
        server.throttleExamine = true
        await #expect(throws: IMAPError.self) {
            try await FakeIMAPService(server: server).withSession { try await FolderSurvey.run(session: $0) }
        }
    }

    @Test("concerns: exactly 10,000, and 100,000 or more")
    func concerns() {
        #expect(FolderSurveyLine(folder: "a", exists: 10_000).concern?.contains("10,000") == true)
        #expect(FolderSurveyLine(folder: "a", exists: 100_000).concern?.contains("100,000") == true)
        #expect(FolderSurveyLine(folder: "a", exists: 9_999).concern == nil)
    }
}
