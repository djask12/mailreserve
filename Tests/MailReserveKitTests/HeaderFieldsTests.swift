// HeaderFieldsTests.swift — parsing the Message-ID/Subject/From headers fetched before download.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("HeaderFields")
struct HeaderFieldsTests {
    @Test("names are case-insensitive, folded lines are joined, the blank line ends the block")
    func parse() {
        let raw = "Message-ID: <abc@example.com>\r\nSubject: A long\r\n subject line\r\n\tcontinued\r\nFROM: Sender <s@example.com>\r\n\r\nBody: not a header\r\n"
        let fields = HeaderFields.parse(Data(raw.utf8))
        #expect(fields["message-id"] == "<abc@example.com>")
        #expect(fields["subject"] == "A long subject line continued")
        #expect(fields["from"] == "Sender <s@example.com>")
        #expect(fields["body"] == nil)
    }

    @Test("first occurrence wins; bare LF and lines without a colon are tolerated")
    func tolerant() {
        let fields = HeaderFields.parse(Data("Subject: one\nnonsense line\nSubject: two\n".utf8))
        #expect(fields["subject"] == "one")
    }

    @Test("raw Latin-1 bytes don't break parsing")
    func latin1() {
        let fields = HeaderFields.parse(Data([0x53, 0x75, 0x62, 0x6A, 0x65, 0x63, 0x74, 0x3A, 0x20, 0x63, 0x61, 0x66, 0xE9, 0x0D, 0x0A]))
        #expect(fields["subject"]?.hasPrefix("caf") == true)
    }

    @Test("empty input")
    func empty() {
        #expect(HeaderFields.parse(Data()).isEmpty)
    }
}

@Suite("EncodedWords")
struct EncodedWordsTests {
    @Test("RFC 2047 encoded-words", arguments: [
        ("=?UTF-8?B?SMOpbGxvIOKckw==?=", "Héllo ✓"),
        ("=?utf-8?q?caf=C3=A9_au_lait?=", "café au lait"),
        ("=?ISO-8859-1?Q?caf=E9?=", "café"),
        ("=?windows-1252?Q?=93quoted=94?=", "\u{201C}quoted\u{201D}"),
        ("Re: =?UTF-8?B?SMOpbGxv?= there", "Re: Héllo there"),
        ("=?UTF-8?B?SMOp?= =?UTF-8?B?bGxv?=", "Héllo"),  // space between encoded-words is dropped
        ("=?UTF-8?B?SMOpbGxv?=", "Héllo"),
        ("=?UTF-8*en?Q?hi?=", "hi"),
        ("Plain subject", "Plain subject"),
        ("Price =? not encoded", "Price =? not encoded"),
        ("=?UTF-8?X?bad?=", "=?UTF-8?X?bad?="),
        ("=?UTF-8?Q?broken=Z?=", "=?UTF-8?Q?broken=Z?="),
        ("=?UTF-8?B?SMOpbGxv", "=?UTF-8?B?SMOpbGxv"),
        ("=?unknown-charset?Q?abc?=", "abc"),
        ("=?UTF-8?B?SMOpbGxv?=", "Héllo"),
    ])
    func decode(_ input: String, _ expected: String) {
        #expect(EncodedWords.decode(input) == expected)
    }

    @Test("base64 without padding still decodes")
    func unpadded() {
        #expect(EncodedWords.decode("=?UTF-8?B?SMOpbGxv4pyT?=") == "Héllo✓")
        #expect(EncodedWords.decode("=?UTF-8?B?aGk?=") == "hi")
    }
}
