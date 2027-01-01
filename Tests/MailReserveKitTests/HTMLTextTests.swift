// HTMLTextTests.swift — getting readable, searchable text out of HTML emails.

import Testing
@testable import MailReserveKit

@Suite("HTMLText")
struct HTMLTextTests {
    @Test("tags, blocks and hidden content", arguments: [
        ("<p>One</p><p>Two</p>", "One\nTwo"),
        ("<b>H</b>ello <i>you</i>", "Hello you"),  // inline tags don't split words
        ("a<br>b<BR/>c", "a\nb\nc"),
        ("<tr><td>Total</td><td>25</td></tr>", "Total 25"),
        ("<style>p { color: red }</style>x<script>if (a < b) { '</p>' }</SCRIPT >y", "xy"),
        ("<head><title>T</title><meta charset=utf-8></head><body>shown", "shown"),
        ("a<!-- hidden <b> -->b<!--[if mso]>outlook<![endif]-->c", "abc"),
        ("<a title=\"x > y\" href='z'>link</a>", "link"),
        ("a<!-->b<!-- x -->c", "abc"),
        ("<img src=x ALT='Big &amp; red'><img data-alt=\"no\" alt=\"Sale\">now<img alt=\"\"><img>", "Big & red Sale now"),
        ("  lots \n\n of \t space  ", "lots of space"),
        ("3 < 5 and 7 > 2 <3", "3 < 5 and 7 > 2 <3"),
        ("plain text", "plain text"),
        ("", ""),
    ])
    func tags(_ html: String, _ expected: String) {
        #expect(HTMLText.plainText(from: html) == expected)
    }

    @Test("entities", arguments: [
        ("Tom &amp; Jerry &lt;3", "Tom & Jerry <3"),
        ("caf&eacute; &euro;5 &yuml;&frac12;&Agrave;", "café €5 ÿ½À"),
        ("it&#8217;s &#x2014; &#146;", "it’s — ’"),
        ("a&nbsp;&nbsp;b", "a b"),
        ("AT&T &unknown; &#0; &#xFFFFFFFF; &", "AT&T &unknown; &#0; &#xFFFFFFFF; &"),
        ("&copy 2026", "© 2026"),
    ])
    func entities(_ html: String, _ expected: String) {
        #expect(HTMLText.plainText(from: html) == expected)
    }

    @Test("invisible characters newsletters add are dropped, emoji stay whole")
    func invisible() {
        #expect(HTMLText.plainText(from: "Sale&zwnj;&nbsp;&zwnj;&nbsp;&#847; in\u{AD}voice\u{200B}") == "Sale\u{200C} invoice")
        #expect(HTMLText.plainText(from: "👩‍💻") == "👩‍💻")
    }

    @Test("unclosed tags, quotes and comments keep what can be read")
    func broken() {
        #expect(HTMLText.plainText(from: "a<b") == "a")
        #expect(HTMLText.plainText(from: "a <a href=\"x>b</a> c") == "a b c")
        #expect(HTMLText.plainText(from: "a<!-- x>b") == "ab")
        #expect(HTMLText.plainText(from: "a<style>b") == "a")
        #expect(HTMLText.plainText(from: "a<") == "a<")
    }

    @Test("deliberately broken HTML doesn't take quadratic time", .timeLimit(.minutes(1)), arguments: [
"<!--", "<a \"", "<img alt=\"", "<", "&", "<a '>\"", "</",
    ])
    func hostile(_ piece: String) {
        _ = HTMLText.plainText(from: String(repeating: piece, count: 200_000))
    }
}
