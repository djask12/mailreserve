// MessageIdentityTests.swift — identity parsing, keys and hashes.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("MessageIdentity")
struct MessageIdentityTests {
    @Test("Message-ID header: brackets and whitespace dropped, case kept, empty rejected")
    func header() {
        #expect(MessageIdentity(messageIDHeader: "  <ABC.123@Example.com> ") == .messageID("ABC.123@Example.com"))
        #expect(MessageIdentity(messageIDHeader: "no-brackets@example.com") == .messageID("no-brackets@example.com"))
        #expect(MessageIdentity(messageIDHeader: "   ") == nil)
        #expect(MessageIdentity(messageIDHeader: "<>") == nil)
    }

    @Test("keys round-trip", arguments: [
        MessageIdentity.gmail(1826703174357283193),
        .messageID("spike-1@example.com"),
        .contentHash(String(repeating: "ab", count: 32)),
    ])
    func keyRoundTrip(_ identity: MessageIdentity) {
        #expect(MessageIdentity(key: identity.key) == identity)
    }

    @Test("unknown or malformed keys don't parse", arguments: ["", "gmail:x", "mid:", "sha256:short", "other:1"])
    func badKeys(_ key: String) {
        #expect(MessageIdentity(key: key) == nil)
    }

    @Test("content hash is SHA-256 (NIST test vector for \"abc\")")
    func sha256() {
        #expect(MessageIdentity.contentHash(of: Data("abc".utf8))
            == .contentHash("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
    }

    @Test("short hash is 8 hex digits, stable, and differs between identities")
    func shortHash() {
        let a = MessageIdentity.messageID("a@example.com").shortHash
        #expect(a.count == 8 && a.allSatisfy(\.isHexDigit))
        #expect(a == MessageIdentity.messageID("a@example.com").shortHash)
        #expect(a != MessageIdentity.messageID("b@example.com").shortHash)
    }
}
