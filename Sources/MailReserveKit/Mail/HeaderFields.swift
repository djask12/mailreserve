// HeaderFields.swift — reads the few header lines MailReserve fetches before downloading a message
// (Message-ID, Subject, From). Handles folded (multi-line) headers and non-UTF-8 bytes.

import Foundation

public enum HeaderFields {
    /// Parses raw header bytes into lowercased name -> unfolded value. The first occurrence of a
    /// name wins. Values are not decoded; see `EncodedWords.decode`.
    public static func parse(_ data: Data) -> [String: String] {
        // Headers are supposed to be ASCII, but real mail has raw UTF-8 and Latin-1.
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var fields: [String: String] = [:]
        var currentName: String?
        var currentValue = ""

        func flush() {
            if let name = currentName, fields[name] == nil {
                fields[name] = currentValue.trimmingCharacters(in: .whitespaces)
            }
            currentName = nil
            currentValue = ""
        }

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            if line.isEmpty { flush(); break }  // blank line ends the header block
            if let first = line.first, first == " " || first == "\t" {
                // Folded continuation of the previous header.
                currentValue += " " + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            flush()
            guard let colon = line.firstIndex(of: ":") else { continue }
            currentName = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            currentValue = String(line[line.index(after: colon)...])
        }
        flush()
        return fields
    }
}

/// Decodes RFC 2047 encoded-words such as "=?UTF-8?B?SMOpbGxv?=" in Subject and From.
public enum EncodedWords {
    public static func decode(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        var result = ""
        var remainder = Substring(value)
        var previousWasEncoded = false
        while let start = remainder.range(of: "=?") {
            let before = remainder[..<start.lowerBound]
            guard let word = parseWord(remainder[start.lowerBound...]) else {
                // Not a valid encoded-word: keep the "=?" literally and move on.
                result += before + "=?"
                remainder = remainder[start.upperBound...]
                previousWasEncoded = false
                continue
            }
            // Whitespace between two encoded-words is dropped (RFC 2047 §6.2).
            if !(previousWasEncoded && before.allSatisfy(\.isWhitespace)) { result += before }
            result += word.decoded
            remainder = word.rest
            previousWasEncoded = true
        }
        return result + remainder
    }

    /// Parses "=?charset?B|Q?text?=" at the start of `input`.
    private static func parseWord(_ input: Substring) -> (decoded: String, rest: Substring)? {
        let body = input.dropFirst(2)
        let parts = body.split(separator: "?", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].count == 1 else { return nil }
        let charset = parts[0].split(separator: "*").first.map(String.init) ?? ""  // drop RFC 2231 language
        let encoding = parts[1].uppercased()
        guard let end = parts[2].range(of: "?=") else { return nil }
        let text = parts[2][..<end.lowerBound]
        let rest = parts[2][end.upperBound...]

        let bytes: Data?
        switch encoding {
        case "B": bytes = Data(base64Encoded: String(text), options: .ignoreUnknownCharacters)
            ?? Data(base64Encoded: String(text) + String(repeating: "=", count: (4 - text.count % 4) % 4))
        case "Q": bytes = decodeQ(text)
        default: return nil
        }
        guard let bytes, let decoded = string(from: bytes, charset: charset) else { return nil }
        return (decoded, rest)
    }

    /// Q encoding: "_" is a space, "=XX" is a hex byte.
    private static func decodeQ(_ text: Substring) -> Data? {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "_" {
                data.append(0x20)
            } else if character == "=" {
                let hexEnd = text.index(index, offsetBy: 3, limitedBy: text.endIndex) ?? text.endIndex
                guard text.distance(from: index, to: hexEnd) == 3, let byte = UInt8(text[text.index(after: index)..<hexEnd], radix: 16) else {
                    return nil
                }
                data.append(byte)
                index = hexEnd
                continue
            } else {
                data.append(contentsOf: String(character).utf8)
            }
            index = text.index(after: index)
        }
        return data
    }

    /// Charsets seen in practice. Unknown ones are tried as UTF-8, then Latin-1.
    private static func string(from bytes: Data, charset: String) -> String? {
        let encodings: [String: String.Encoding] = [
            "utf-8": .utf8, "utf8": .utf8, "us-ascii": .ascii, "ascii": .ascii,
            "iso-8859-1": .isoLatin1, "latin1": .isoLatin1, "iso-8859-15": .isoLatin1,
            "windows-1252": .windowsCP1252, "cp1252": .windowsCP1252,
            "iso-8859-2": .isoLatin2, "windows-1250": .windowsCP1250, "windows-1251": .windowsCP1251,
            "shift_jis": .shiftJIS, "iso-2022-jp": .iso2022JP, "euc-jp": .japaneseEUC,
            "utf-16": .utf16,
        ]
        if let encoding = encodings[charset.lowercased()], let text = String(data: bytes, encoding: encoding) {
            return text
        }
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1)
    }
}
