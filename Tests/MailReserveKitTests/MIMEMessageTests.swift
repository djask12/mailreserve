// MIMEMessageTests.swift — reading whole emails: nested parts, encodings, attachments, and the
// broken and hostile messages that real mailboxes contain. Every sample here is made up.

import Foundation
import Testing
@testable import MailReserveKit

/// Builds a message with the CRLF line endings real mail has.
private func message(_ text: String) -> MIMEMessage {
    MIMEMessage(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
}

@Suite("MIMEMessage")
struct MIMEMessageTests {
    @Test("a plain message: headers, recipients and text")
    func plain() {
        let mail = message("""
            From: =?UTF-8?B?Wm/Dqw==?= <zoe@example.com>
            To: a@example.com
            Cc: "B, Person" <b@example.com>
            Subject: =?UTF-8?Q?caf=C3=A9?=

            Hello there.
            Second line.
            """)
        #expect(mail.from == "Zoë <zoe@example.com>")
        #expect(mail.subject == "café")
        #expect(mail.recipients == "a@example.com, \"B, Person\" <b@example.com>")
        #expect(mail.searchableText == "Hello there.\r\nSecond line.")
        #expect(mail.html == nil)
        #expect(mail.attachments.isEmpty)
    }

    private static let mixed = """
        Subject: Invoice
        Content-Type: multipart/mixed; boundary="outer"

        This is a message in MIME format.
        --outer
        Content-Type: multipart/related; boundary=outer2

        --outer2
        Content-Type: multipart/alternative; boundary="in ner"

        --in ner
        Content-Type: text/plain; charset=utf-8

        View in your browser
        --in ner
        Content-Type: text/html; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        <p>Your invoice total is =E2=82=AC25, thank you for the order</p><img src=3D"cid:logo">
        --in ner--
        --outer2
        Content-Type: image/png; name=logo.png
        Content-ID: <logo>
        Content-Transfer-Encoding: base64

        iVBORw==
        --outer2--
        --outer
        Content-Type: application/pdf
        Content-Disposition: attachment; filename*=UTF-8''caf%C3%A9.pdf
        Content-Transfer-Encoding: base64

        JVBERi0=
        --outer--
        Ignored text after the end.
        """

    @Test("nested parts: text, HTML, inline image and attachment are told apart")
    func nested() throws {
        let mail = message(Self.mixed)
        #expect(mail.plainText == "View in your browser")
        #expect(mail.html?.contains("€25") == true)
        // The HTML says more than the plain version, so that's what is searched.
        #expect(mail.searchableText == "Your invoice total is €25, thank you for the order")
        #expect(mail.attachments.map(\.fileName) == ["café.pdf"])
        #expect(mail.attachments.first?.decodedData() == Data("%PDF-".utf8))
        #expect(mail.part(contentID: "logo")?.decodedData() == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(mail.part(contentID: "nope") == nil)
    }

    @Test("a message cut off at any point still parses")
    func truncated() {
        let whole = Data(Self.mixed.utf8)
        for length in 0...whole.count { _ = MIMEMessage(whole.prefix(length)).searchableText }
        let cut = MIMEMessage(whole.prefix(whole.count - 60))
        #expect(cut.attachments.count == 1)
    }

    @Test("boundaries: missing, unnamed, and one that starts like another")
    func boundaries() {
        let unnamed = message("Content-Type: multipart/mixed\n\n--abc\n\nfound\n--abc--\n")
        #expect(unnamed.searchableText == "found")
        let missing = message("Content-Type: multipart/mixed; boundary=zzz\n\njust text\n")
        #expect(missing.searchableText == "just text")
        let similar = message("Content-Type: multipart/mixed; boundary=a\n\n--a\n\none\n--ab\ntwo\n--a--\n")
        #expect(similar.searchableText == "one\r\n--ab\r\ntwo")
    }

    @Test("a forwarded message is an attachment whose text can be searched")
    func forwarded() {
        let mail = message("""
            Content-Type: multipart/mixed; boundary=b

            --b

            See below
            --b
            Content-Type: message/rfc822

            Subject: Original
            From: old@example.com

            Old text
            --b--
            """)
        #expect(mail.searchableText == "See below\nOriginal\nold@example.com\nOld text")
        #expect(mail.attachments.map(\.contentType) == ["message/rfc822"])
    }

    @Test("signatures and delivery reports aren't attachments, attached text files are")
    func whatCountsAsAttachment() {
        let mail = message("""
            Content-Type: multipart/signed; boundary=b

            --b
            Content-Type: text/plain

            Body
            --b
            Content-Type: text/plain; name="notes.txt"

            Not the body
            --b
            Content-Type: application/pkcs7-signature; name=smime.p7s

            xx
            --b--
            """)
        #expect(mail.searchableText == "Body")
        #expect(mail.attachments.map(\.fileName) == ["notes.txt"])
    }

    @Test("a signature marked as an attachment still isn't one")
    func attachedSignature() {
        let mail = message("""
            Content-Type: multipart/signed; boundary=b

            --b

            Body
            --b
            Content-Type: application/x-pkcs7-signature; name=smime.p7s
            Content-Disposition: attachment; filename=smime.p7s

            xx
            --b--
            """)
        #expect(mail.attachments.isEmpty)
    }

    @Test("a photo with a Content-ID is an attachment unless the HTML shows it")
    func inlinePhotos() {
        let mail = message("""
            Content-Type: multipart/mixed; boundary=b

            --b
            Content-Type: text/html

            <img src="cid:shown@x"><img src="cid:also%40x">
            --b
            Content-Type: image/jpeg; name=shown.jpg
            Content-Disposition: inline; filename=shown.jpg
            Content-ID: <shown@x>

            xx
            --b
            Content-Type: image/jpeg; name=also.jpg
            Content-ID: <also@x>

            xx
            --b
            Content-Type: image/jpeg; name=photo.jpg
            Content-Disposition: inline; filename=photo.jpg
            Content-ID: <photo@x>

            xx
            --b--
            """)
        #expect(mail.attachments.map(\.fileName) == ["photo.jpg"])
    }

    @Test("HTML sent as plain text is cleaned up; addresses in real plain text are kept")
    func mislabelledHTML() {
        #expect(message("Content-Type: text/plain\n\n<div>Big <a href=x>sale</a></div>").searchableText == "Big sale")
        #expect(message("\nWrite to <help@example.com>").searchableText == "Write to <help@example.com>")
    }

    @Test("bare LF line endings, no headers, no body, nothing at all")
    func minimal() {
        #expect(MIMEMessage(Data("Subject: x\n\nbody".utf8)).searchableText == "body")
        #expect(MIMEMessage(Data("\nbody only".utf8)).searchableText == "body only")
        #expect(MIMEMessage(Data("Subject: only".utf8)).subject == "only")
        #expect(MIMEMessage(Data()).searchableText == "")
    }

    @Test("works on a slice whose indexes don't start at zero")
    func slice() {
        let data = Data("junkSubject: x\n\nbody".utf8).dropFirst(4)
        #expect(MIMEMessage(data).subject == "x")
        #expect(MIMEMessage(data).searchableText == "body")
    }

    // MARK: Hostile input

    @Test("nesting and part counts are limited")
    func limits() {
        var deep = "deepest"
        for level in 0..<200 { deep = "Content-Type: multipart/mixed; boundary=b\(level)\n\n--b\(level)\n\(deep)\n--b\(level)--\n" }
        _ = message(deep).searchableText

        let many = "Content-Type: multipart/mixed; boundary=b\n\n" + String(repeating: "--b\n\nx\n", count: 5_000)
        #expect(message(many).root.children.count < MIMEMessage.maxParts)

        var forwards = "Subject: innermost\n\nx"
        for _ in 0..<100 { forwards = "Content-Type: message/rfc822\n\n" + forwards }
        _ = message(forwards).searchableText
    }

    @Test("a 35 MB attachment is read whole")
    func large() {
        let line = String(repeating: "QUFB", count: 19) + "\r\n"  // "AAA" in base64
        var data = Data("Content-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\n\r\nhi\r\n--b\r\nContent-Disposition: attachment; filename=a.bin\r\nContent-Transfer-Encoding: base64\r\n\r\n".utf8)
        let lines = 35_000_000 / line.utf8.count
        data.append(Data(String(repeating: line, count: lines).utf8))
        data.append(Data("--b--\r\n".utf8))
        let mail = MIMEMessage(data)
        #expect(mail.searchableText == "hi")
        #expect(mail.attachments.first?.decodedData().count == lines * 57)
    }
}

@Suite("Body encodings")
struct BodyEncodingTests {
    @Test("transfer encodings, including damaged ones", arguments: [
        ("base64", "SGVsbG8=", "Hello"),
        ("Base-64", "SGVs\r\nbG8=", "Hello"),
        ("base64", "SGVsbG8", "Hello"),  // padding missing
        ("base64", "SGVsbG8=\r\n-- \r\nlist footer", "Hello"),
        ("quoted-printable", "caf=C3=A9 =\r\nau lait", "café au lait"),
        ("quoted-printable", "a=  \nb=", "ab"),
        ("quoted-printable", "1+1=2 =ZZ", "1+1=2 =ZZ"),
        ("7bit", "as=20is", "as=20is"),
        ("made-up", "as is", "as is"),
    ])
    func transfer(_ name: String, _ input: String, _ expected: String) {
        #expect(String(decoding: TransferEncoding.decode(Data(input.utf8), name: name), as: UTF8.self) == expected)
    }

    @Test("charsets, including wrong and missing ones", arguments: [
        ("utf-8", [0xC3, 0xA9], "é"),
        ("UTF-8", [0x61, 0xFF, 0x62], "a\u{FFFD}b"),
        ("iso-8859-1", [0x93, 0xE9, 0x94], "“é”"),  // really Windows-1252
        ("windows-1252", [0x81, 0xE9], "\u{81}é"),  // 0x81 is undefined there
        ("iso-8859-15", [0xA4, 0xE9], "€é"),
        ("us-ascii", [0xE9], "é"),
        ("no-such-charset", [0xC3, 0xA9], "é"),
        ("shift_jis", [0x93, 0xFA], "日"),
    ] as [(String, [UInt8], String)])
    func charsets(_ name: String, _ bytes: [UInt8], _ expected: String) {
        #expect(BodyCharset.decode(Data(bytes), charset: name) == expected)
        // The same bytes with no charset must still give some text.
        #expect(!BodyCharset.decode(Data(bytes), charset: nil).isEmpty)
    }

    #if canImport(Darwin)
    @Test("charsets that only macOS is sure to have", arguments: [
        ("gb2312", [0xC4, 0xE3], "你"), ("big5", [0xA7, 0x41], "你"), ("euc-kr", [0xB0, 0xA1], "가"), ("koi8-r", [0xC1], "а"),
    ] as [(String, [UInt8], String)])
    func macCharsets(_ name: String, _ bytes: [UInt8], _ expected: String) {
        #expect(BodyCharset.decode(Data(bytes), charset: name) == expected)
    }
    #endif

    @Test("an HTML page's own charset is used when the headers don't name one")
    func htmlMeta() {
        var data = Data("Content-Type: text/html\n\n<meta charset=\"shift_jis\"><p>".utf8)
        data.append(contentsOf: [0x93, 0xFA])
        #expect(MIMEMessage(data).searchableText == "日")
    }

    @Test("header parameters", arguments: [
        ("text/plain; charset=\"utf-8\"", "charset", "utf-8"),
        ("TEXT/Plain ; Charset = x", "charset", "x"),
        ("a/b; name=\"semi;colon \\\"q\\\"\"", "name", "semi;colon \"q\""),
        ("a/b; name*0=\"long \"; name*1=name", "name", "long name"),
        ("a/b; name*1*=%C3%A9; name*0*=UTF-8''caf", "name", "café"),
        ("a/b; name=old; name*=iso-8859-1'en'%E9", "name", "é"),
        ("a/b; =x; junk; name=ok; name=second", "name", "ok"),
    ])
    func parameters(_ raw: String, _ name: String, _ expected: String) {
        #expect(HeaderValue(raw).parameters[name] == expected)
    }
}
