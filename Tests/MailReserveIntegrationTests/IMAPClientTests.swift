// IMAPClientTests.swift — the real IMAP client (NIOIMAPService) against GreenMail: login, folders,
// EXAMINE, UID listing, metadata and byte-exact bodies, including a folder big enough that a
// one-line "UID SEARCH ALL" answer would break swift-nio-imap's 8 KB line limit (the M0 Yahoo bug).

import Foundation
import Testing
@testable import MailReserveKit

@Suite("IMAP client against GreenMail", .enabled(if: IntegrationEnvironment.isEnabled))
struct IMAPClientTests {
    func service(password: String = IntegrationEnvironment.password) throws -> NIOIMAPService {
        let settings = IMAPConnectionSettings(
            endpoint: ServerEndpoint(host: try IntegrationEnvironment.requireHost(), port: Int(IntegrationEnvironment.plainPort)),
            username: IntegrationEnvironment.user, password: password, tls: .plaintextForTesting
        )
        return NIOIMAPService(settings: settings)
    }

    func folder(named name: String, in session: any IMAPSession) async throws -> IMAPFolder {
        try #require(try await session.listFolders().first { $0.name == name })
    }

    @Test("a wrong password is reported as an authentication failure")
    func wrongPassword() async throws {
        await #expect(throws: IMAPError.self) {
            try await service(password: "not-the-password").withSession { _ in }
        }
        do {
            _ = try await service(password: "not-the-password").withSession { _ in }
        } catch let error as IMAPError {
            guard case .authenticationFailed = error else { Issue.record("expected authenticationFailed, got \(error)"); return }
        }
    }

    @Test("login learns capabilities; LIST returns nested folders with their path")
    func foldersAndCapabilities() async throws {
        let name = GreenMailSeeder.uniqueFolder()
        let seeder = try GreenMailSeeder()
        try seeder.createFolder(name)
        try seeder.createFolder("\(name).Q1")

        try await service().withSession { session in
            #expect(session.capabilities.contains("IMAP4REV1"))
            let folders = try await session.listFolders()
            #expect(folders.contains { $0.name == "INBOX" })
            let child = try #require(folders.first { $0.name == "\(name).Q1" })
            #expect(child.pathComponents == [name, "Q1"])
            #expect(child.isSelectable)
        }
    }

    @Test("EXAMINE, UID listing, metadata and byte-exact bodies")
    func roundTrip() async throws {
        let name = GreenMailSeeder.uniqueFolder()
        let seeder = try GreenMailSeeder()
        try seeder.createFolder(name)
        let raws = [
            GreenMailSeeder.message(id: "\(name)-1@example.com", subject: "=?UTF-8?B?SMOpbGxvIOKckw==?=",
                                    from: "=?UTF-8?Q?Andr=C3=A9?= <andre@example.com>"),
            GreenMailSeeder.message(id: "\(name)-2@example.com", subject: "Plain subject", extraBytes: 200_000),
            GreenMailSeeder.message(id: "\(name)-3@example.com", subject: "Third"),
        ]
        for raw in raws { try seeder.append(raw, to: name) }

        try await service().withSession { session in
            let target = try await folder(named: name, in: session)
            let status = try await session.examine(target)
            #expect(status.exists == 3)
            #expect(status.uidValidity != nil)

            let uids = try await session.uids(inSequenceRange: 1...status.exists)
            #expect(uids.count == 3 && uids == uids.sorted())
            #expect(try await session.uids(inSequenceRange: 2...3) == Array(uids.suffix(2)))

            let metadata = try await session.metadata(forUIDs: uids)
            #expect(metadata.map(\.uid) == uids)
            #expect(metadata.map(\.size) == raws.map(\.count))
            #expect(metadata[0].subject == "Héllo ✓")
            #expect(metadata[0].from == "André <andre@example.com>")
            #expect(metadata[0].headerIdentity == .messageID("\(name)-1@example.com"))
            #expect(metadata[1].subject == "Plain subject")
            // 02-Jan-2025 14:03:09 -0800
            #expect(metadata.allSatisfy { $0.internalDate.timeIntervalSince1970 == 1_735_855_389 })

            let receiver = CollectingReceiver()
            try await session.fetchBodies(uids: uids, into: receiver)
            #expect(receiver.bodies.count == 3)
            for (uid, raw) in zip(uids, raws) {
                #expect(receiver.bodies[uid] == Data(raw), "message \(uid) differs from what was appended")
            }
            #expect(receiver.announcedSizes == raws.map(\.count))
        }
    }

    @Test("listing 1,200 UIDs works where one-line UID SEARCH ALL would exceed 8 KB")
    func largeFolder() async throws {
        let name = GreenMailSeeder.uniqueFolder()
        let seeder = try GreenMailSeeder()
        try seeder.createFolder(name)
        for index in 1...1_200 {
            try seeder.append(GreenMailSeeder.message(id: "\(name)-\(index)@example.com", subject: "n\(index)"), to: name)
        }

        try await service().withSession { session in
            let status = try await session.examine(try await folder(named: name, in: session))
            #expect(status.exists == 1_200)
            let uids = try await session.uids(inSequenceRange: 1...status.exists)
            #expect(uids.count == 1_200)
            #expect(Set(uids).count == 1_200)
            let metadata = try await session.metadata(forUIDs: Array(uids.suffix(600)))
            #expect(metadata.count == 600)
        }
    }

    @Test("an empty folder and unknown UIDs are handled quietly")
    func emptyFolder() async throws {
        let name = GreenMailSeeder.uniqueFolder()
        try GreenMailSeeder().createFolder(name)
        try await service().withSession { session in
            let status = try await session.examine(try await folder(named: name, in: session))
            #expect(status.exists == 0)
            #expect(try await session.metadata(forUIDs: [999_999]).isEmpty)
            #expect(try await session.uids(inSequenceRange: 0...0).isEmpty)
            try await session.fetchBodies(uids: [], into: CollectingReceiver())
        }
    }

    @Test("real connections verify certificates: GreenMail's self-signed one is rejected")
    func certificateVerification() async throws {
        // TLS can't use an IP address as the server name, so 127.0.0.1 is asked for as "localhost".
        let host = try IntegrationEnvironment.requireHost()
        let settings = IMAPConnectionSettings(
            endpoint: ServerEndpoint(host: host == "127.0.0.1" ? "localhost" : host, port: IntegrationEnvironment.tlsPort),
            username: IntegrationEnvironment.user, password: IntegrationEnvironment.password, tls: .tls
        )
        do {
            try await NIOIMAPService(settings: settings).withSession { _ in }
            Issue.record("connected to a server with a self-signed certificate")
        } catch {
            #expect(String(describing: error).contains("CERTIFICATE_VERIFY_FAILED"), "unexpected error: \(error)")
        }
    }

    @Test("EXAMINE on a folder that doesn't exist is a command failure, not a crash")
    func missingFolder() async throws {
        try await service().withSession { session in
            await #expect(throws: IMAPError.self) {
                _ = try await session.examine(IMAPFolder(name: "does-not-exist-\(UUID().uuidString)"))
            }
        }
    }
}

/// Collects streamed bodies in memory, keyed by UID (tests only; the engine streams to disk).
final class CollectingReceiver: MessageBodyReceiver {
    private(set) var bodies: [UInt32: Data] = [:]
    private(set) var announcedSizes: [Int] = []
    private var current = Data()

    func beginBody(byteCount: Int) throws {
        announcedSizes.append(byteCount)
        current = Data()
    }

    func appendBody(_ bytes: Data) throws {
        current.append(bytes)
    }

    func finishMessage(uid: UInt32?) throws {
        if let uid { bodies[uid] = current }
        current = Data()
    }
}
