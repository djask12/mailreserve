// HeaderValue.swift — reads structured headers such as
//   Content-Type: text/plain; charset="utf-8"
//   Content-Disposition: attachment; filename*=UTF-8''caf%C3%A9.pdf
// into the main value and its named parameters.

import Foundation

struct HeaderValue: Equatable, Sendable {
    /// Lowercased, e.g. "text/plain".
    var value: String
    /// Lowercased names. Long or non-English values split by RFC 2231 are already put back together.
    var parameters: [String: String]

    init(_ raw: String) {
        let pieces = Self.split(raw)
        value = (pieces.first ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        var plain: [String: String] = [:]
        // "filename*0*=...", "filename*1=..." -> numbered pieces of "filename".
        var numbered: [String: [(index: Int, text: String, isEncoded: Bool)]] = [:]
        for piece in pieces.dropFirst() {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let name = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let text = Self.unquote(piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces))
            guard !name.isEmpty else { continue }
            let parts = name.split(separator: "*", omittingEmptySubsequences: false)
            if parts.count == 1 {
                if plain[name] == nil { plain[name] = text }
            } else {
                let index = Int(parts[1]) ?? 0
                numbered[String(parts[0]), default: []].append((index, text, name.hasSuffix("*")))
            }
        }
        // The RFC 2231 form is the better one when a sender includes both.
        for (name, pieces) in numbered { plain[name] = Self.join(pieces.sorted { $0.index < $1.index }) }
        parameters = plain
    }

    /// Splits on ";", ignoring any inside quotes.
    private static func split(_ raw: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for character in raw {
            if escaped {
                escaped = false
            } else if inQuotes, character == "\\" {
                escaped = true
            } else if character == "\"" {
                inQuotes.toggle()
            } else if character == ";", !inQuotes {
                pieces.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        pieces.append(current)
        return pieces
    }

    private static func unquote(_ text: String) -> String {
        guard text.hasPrefix("\"") else { return text }
        var result = ""
        var escaped = false
        for character in text.dropFirst() {
            if escaped {
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                break
            } else {
                result.append(character)
            }
        }
        return result
    }

    /// Joins RFC 2231 pieces. The first encoded one starts with charset'language'.
    private static func join(_ pieces: [(index: Int, text: String, isEncoded: Bool)]) -> String {
        var charset: String?
        var bytes = Data()
        for (position, piece) in pieces.enumerated() {
            var text = piece.text
            if position == 0, piece.isEncoded {
                let parts = text.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count == 3 {
                    charset = String(parts[0])
                    text = String(parts[2])
                }
            }
            bytes.append(piece.isEncoded ? percentDecoded(text) : Data(text.utf8))
        }
        return BodyCharset.decode(bytes, charset: charset)
    }

    private static func percentDecoded(_ text: String) -> Data {
        let input = [UInt8](text.utf8)
        var output = Data()
        var index = 0
        while index < input.count {
            if input[index] == UInt8(ascii: "%"), index + 2 < input.count,
               let high = TransferEncoding.hex(input[index + 1]), let low = TransferEncoding.hex(input[index + 2]) {
                output.append(high << 4 | low)
                index += 3
            } else {
                output.append(input[index])
                index += 1
            }
        }
        return output
    }
}
