// HTMLText.swift — the readable text of an HTML email, for searching and one-line previews.
// Not a browser: it drops tags, scripts and styles, decodes entities like &amp; and keeps line
// breaks where blocks end. Works on Linux, and takes time proportional to the input's length even
// for deliberately broken HTML.

import Foundation

public enum HTMLText {
    public static func plainText(from html: String) -> String {
        var reader = Reader(input: [UInt8](html.utf8))
        return reader.run()
    }

    /// True for text that is really HTML. Looks for closing tags, which plain text doesn't have;
    /// "<name@example.com>" isn't enough.
    public static func looksLikeHTML(_ text: String) -> Bool {
        guard text.contains("</") else { return false }
        return ["</p>", "</div>", "</td>", "</a>", "</span>", "</body>", "</html>"].contains {
            text.range(of: $0, options: .caseInsensitive) != nil
        }
    }

    /// Tags whose content is never shown as text.
    private static let hiddenTags: Set<String> = ["script", "style", "title", "template"]
    /// Tags that end a line.
    private static let blockTags: Set<String> = [
        "address", "article", "blockquote", "br", "center", "dd", "div", "dl", "dt", "footer", "form", "h1", "h2",
        "h3", "h4", "h5", "h6", "header", "hr", "li", "ol", "p", "pre", "section", "table", "tr", "ul",
    ]
    /// Tags that separate words but not lines.
    private static let spacingTags: Set<String> = ["td", "th", "option", "button"]

    private struct Reader {
        let input: [UInt8]
        var index = 0
        var output = TextOutput()
        /// Set after a quote is found to be never closed; from then on quotes in tags are ignored, so
        /// the rest of the input isn't rescanned for every tag.
        var ignoreQuotes = false
        var noMoreCommentEnds = false

        mutating func run() -> String {
            while index < input.count {
                switch input[index] {
                case UInt8(ascii: "<"): readTag()
                case UInt8(ascii: "&"): readEntity()
                default:
                    output.append(input[index])
                    index += 1
                }
            }
            return output.text
        }

        private mutating func readTag() {
            guard index + 1 < input.count else {
                output.append(input[index])
                index += 1
                return
            }
            if starts(with: "<!--", at: index) {
                skipComment()
                return
            }
            let next = input[index + 1]
            let isClosing = next == UInt8(ascii: "/")
            guard isClosing || isLetter(next) || next == UInt8(ascii: "!") || next == UInt8(ascii: "?") else {
                output.append(input[index])  // "a < b"
                index += 1
                return
            }
            let nameStart = isClosing ? index + 2 : index + 1
            var nameEnd = nameStart
            while nameEnd < input.count, isLetter(input[nameEnd]) || isDigit(input[nameEnd]) { nameEnd += 1 }
            let name = String(decoding: input[nameStart..<nameEnd], as: UTF8.self).lowercased()
            index = endOfTag(from: nameEnd)

            if name == "img" {
                // Many newsletters are only pictures; their descriptions are the only text there is.
                output.space()
                for byte in HTMLText.plainText(from: altText(in: input[nameEnd..<index])).utf8 { output.append(byte) }
                output.space()
            }
            if !isClosing, HTMLText.hiddenTags.contains(name) { skipContent(of: name) }
            if HTMLText.blockTags.contains(name) {
                output.newLine()
            } else if HTMLText.spacingTags.contains(name) {
                output.space()
            }
        }

        /// The value of a quoted alt="..." attribute, or "".
        private func altText(in tag: ArraySlice<UInt8>) -> String {
            var quote: UInt8?
            var valueStart = tag.startIndex
            var isAlt = false
            for position in tag.indices {
                let byte = tag[position]
                if let open = quote {
                    guard byte == open else { continue }
                    if isAlt { return String(decoding: tag[valueStart..<position], as: UTF8.self) }
                    quote = nil
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                    valueStart = position + 1
                    // What came just before the quote: a space (or quote), then "alt=".
                    let before = tag[max(tag.startIndex, position - 5)..<position].map(lowercased)
                    isAlt = before.count == 5 && !isLetter(before[0]) && before[0] != UInt8(ascii: "-")
                        && before.dropFirst().elementsEqual("alt=".utf8)
                }
            }
            return ""
        }

        /// Just past the ">" that ends the tag. A ">" inside a quoted attribute doesn't count.
        private mutating func endOfTag(from start: Int) -> Int {
            if !ignoreQuotes {
                var quote: UInt8?
                var position = start
                while position < input.count {
                    let byte = input[position]
                    if let open = quote {
                        if byte == open { quote = nil }
                    } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                        quote = byte
                    } else if byte == UInt8(ascii: ">") {
                        return position + 1
                    }
                    position += 1
                }
                ignoreQuotes = true
            }
            var position = start
            while position < input.count, input[position] != UInt8(ascii: ">") { position += 1 }
            return min(position + 1, input.count)
        }

        private mutating func skipComment() {
            if !noMoreCommentEnds {
                var position = index + 2  // so that "<!-->", an empty comment, ends itself
                while position < input.count {
                    if input[position] == UInt8(ascii: "-"), starts(with: "-->", at: position) {
                        index = position + 3
                        return
                    }
                    position += 1
                }
                noMoreCommentEnds = true
            }
            // Never closed: skip only to the next ">" rather than lose the rest of the message.
            while index < input.count, input[index] != UInt8(ascii: ">") { index += 1 }
            index = min(index + 1, input.count)
        }

        /// Moves to the closing tag, or to the end when there isn't one (as browsers do).
        private mutating func skipContent(of name: String) {
            let closing = [UInt8]("</\(name)".utf8)
            while index < input.count {
                if input[index] == UInt8(ascii: "<"), index + closing.count <= input.count,
                   zip(closing, input[index...]).allSatisfy({ $0 == lowercased($1) }) {
                    return
                }
                index += 1
            }
        }

        private mutating func readEntity() {
            // The longest name here is under 12 characters.
            let limit = min(index + 14, input.count)
            var end = index + 1
            while end < limit, isLetter(input[end]) || isDigit(input[end]) || input[end] == UInt8(ascii: "#") { end += 1 }
            let name = String(decoding: input[(index + 1)..<end], as: UTF8.self)
            guard let scalar = HTMLEntities.scalar(named: name) else {
                output.append(input[index])  // a plain "&"
                index += 1
                return
            }
            output.append(scalar)
            index = end < input.count && input[end] == UInt8(ascii: ";") ? end + 1 : end
        }

        private func starts(with text: StaticString, at position: Int) -> Bool {
            guard position + text.utf8CodeUnitCount <= input.count else { return false }
            return text.withUTF8Buffer { zip($0, input[position...]).allSatisfy { $0 == $1 } }
        }

        private func isLetter(_ byte: UInt8) -> Bool { (97...122).contains(lowercased(byte)) }
        private func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
        private func lowercased(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
    }

    /// Collects text, turning any run of spaces into one space and any run of blank lines into one break.
    private struct TextOutput {
        private var bytes: [UInt8] = []
        private var pending: UInt8?

        var text: String {
            // Done once on the finished text, because these characters are several bytes long.
            HTMLText.removeInvisible(String(decoding: bytes, as: UTF8.self))
        }

        mutating func space() { if pending == nil { pending = 0x20 } }
        mutating func newLine() { pending = 0x0A }

        mutating func append(_ byte: UInt8) {
            if byte == 0x20 || (0x09...0x0D).contains(byte) {
                space()
                return
            }
            if let separator = pending, !bytes.isEmpty { bytes.append(separator) }
            pending = nil
            bytes.append(byte)
        }

        mutating func append(_ scalar: Unicode.Scalar) {
            if scalar == "\u{A0}" { return space() }
            for byte in String(Character(scalar)).utf8 { append(byte) }
        }
    }

    /// Newsletters pad the inbox preview with invisible characters, and hide them inside words.
    private static func removeInvisible(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var last: Unicode.Scalar = "\n"
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\u{200B}", "\u{FEFF}", "\u{AD}", "\u{34F}":
                continue
            case "\u{200C}", "\u{200D}":
                // These matter inside Persian words and emoji, but not after a space.
                if last == " " || last == "\n" { continue }
            case " ", "\u{A0}":
                if last == " " || last == "\n" { continue }
                result.append(" ")
                last = " "
                continue
            default: break
            }
            result.append(scalar)
            last = scalar
        }
        return String(result).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
