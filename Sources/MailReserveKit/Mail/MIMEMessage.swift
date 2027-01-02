// MIMEMessage.swift — reads a whole .eml file: who it's from and to, its text, its HTML and its
// attachments. Used for search, and for showing a message.
//
// Emails come from strangers and are often malformed, so parsing never fails: a broken message
// gives whatever can be read. Nesting depth and the number of parts are limited, so a hostile
// message can't exhaust memory or the stack.

import Foundation

public struct MIMEMessage: Sendable {
    /// Lowercased name -> unfolded value, not yet decoded (see `HeaderFields`).
    public let headers: [String: String]
    public let root: MIMEPart

    static let maxDepth = 20
    static let maxParts = 1_000
    /// Real header blocks are a few KB.
    static let maxHeaderBytes = 1_000_000

    public init(_ data: Data) {
        var budget = Self.maxParts
        self.init(data, depth: 0, budget: &budget)
    }

    private init(_ data: Data, depth: Int, budget: inout Int) {
        let (headers, body) = Self.splitHeaders(data)
        self.headers = headers
        root = Self.part(headers: headers, body: body, depth: depth, budget: &budget)
    }

    // MARK: Reading it

    public var subject: String? { decodedHeader("subject") }
    public var from: String? { decodedHeader("from") }

    /// Everyone in To, Cc and Bcc.
    public var recipients: String {
        ["to", "cc", "bcc"].compactMap(decodedHeader).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The HTML version of the message, if it has one.
    public var html: String? { bodyPart("text/html")?.decodedText() }

    /// The plain text version of the message, if it has one.
    public var plainText: String? { bodyPart("text/plain")?.decodedText() }

    /// Everything readable in the message, for searching: no HTML tags, and the text of forwarded
    /// messages included.
    public var searchableText: String { Self.text(of: root, depth: 0) }

    /// Attached files. Images shown inside the HTML, signatures and alternative versions of the text
    /// aren't counted.
    public var attachments: [MIMEPart] {
        var found: [MIMEPart] = []
        Self.collectAttachments(root, inAlternative: false, into: &found)
        // Mail programs give attached photos a Content-ID too, so an image only counts as part of the
        // message when the HTML really shows it.
        guard found.contains(where: \.mayBeInlineImage), let html else { return found }
        return found.filter { part in
            guard part.mayBeInlineImage, let id = part.contentID else { return true }
            let escaped = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id
            return !html.contains("cid:\(id)") && !html.contains("cid:\(escaped)")
        }
    }

    /// The image (or other part) that a `cid:` link in the HTML points to.
    public func part(contentID: String) -> MIMEPart? {
        Self.first(in: root) { $0.contentID == contentID }
    }

    private func decodedHeader(_ name: String) -> String? { headers[name].map(EncodedWords.decode) }

    private func bodyPart(_ type: String) -> MIMEPart? {
        Self.first(in: root) { $0.isBodyText && $0.contentType == type }
    }

    private static func first(in part: MIMEPart, where matches: (MIMEPart) -> Bool) -> MIMEPart? {
        if !part.isMultipart, matches(part) { return part }
        for child in part.children {
            if let found = first(in: child, where: matches) { return found }
        }
        return nil
    }

    private static func text(of part: MIMEPart, depth: Int) -> String {
        if part.contentType == "message/rfc822" {
            guard depth < maxDepth else { return "" }
            let inner = MIMEMessage(part.decodedData())
            return [inner.subject ?? "", inner.from ?? "", text(of: inner.root, depth: depth + 1)]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if part.isBodyText {
            let text = part.decodedText()
            // Some senders put HTML in the part they call plain text.
            return part.contentType == "text/html" || HTMLText.looksLikeHTML(text)
                ? HTMLText.plainText(from: text) : text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let texts = part.children.map { text(of: $0, depth: depth + 1) }
        if part.contentType == "multipart/alternative" {
            // The same message several ways. Take the fullest: the plain version is sometimes only
            // "View this email in your browser".
            return texts.max { $0.utf8.count < $1.utf8.count } ?? ""
        }
        return texts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func collectAttachments(_ part: MIMEPart, inAlternative: Bool, into found: inout [MIMEPart]) {
        if part.isMultipart {
            for child in part.children {
                collectAttachments(child, inAlternative: part.contentType == "multipart/alternative", into: &found)
            }
            return
        }
        if part.isBodyText || machineParts.contains(part.contentType) { return }
        if inAlternative, part.disposition != "attachment" { return }
        found.append(part)
    }

    /// Parts meant for mail programs, not people.
    private static let machineParts: Set<String> = [
        "application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature",
        "message/delivery-status", "message/disposition-notification",
    ]

    // MARK: Parsing

    private static func part(headers: [String: String], body: Data, depth: Int, budget: inout Int) -> MIMEPart {
        budget -= 1
        let type = HeaderValue(headers["content-type"] ?? "text/plain")
        let disposition = HeaderValue(headers["content-disposition"] ?? "")
        var contentType = type.value.contains("/") ? type.value : "text/plain"
        var children: [MIMEPart] = []

        if contentType.hasPrefix("multipart/") {
            if depth < maxDepth, let boundary = type.parameters["boundary"] ?? guessBoundary(body), !boundary.isEmpty {
                // Inside a digest, parts are whole messages unless they say otherwise.
                let defaultType = contentType == "multipart/digest" ? "message/rfc822" : "text/plain"
                for section in sections(of: body, boundary: boundary, limit: budget) {
                    guard budget > 0 else { break }
                    var (childHeaders, childBody) = splitHeaders(section)
                    if childHeaders["content-type"] == nil { childHeaders["content-type"] = defaultType }
                    children.append(part(headers: childHeaders, body: childBody, depth: depth + 1, budget: &budget))
                }
            }
            // No usable sections: better to show the raw text than nothing.
            if children.isEmpty { contentType = "text/plain" }
        }

        let name = disposition.parameters["filename"] ?? type.parameters["name"]
        let contentID = headers["content-id"]?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
        return MIMEPart(
            contentType: contentType,
            fileName: name.map(EncodedWords.decode).flatMap { $0.isEmpty ? nil : $0 },
            contentID: contentID.flatMap { $0.isEmpty ? nil : $0 },
            children: children,
            disposition: disposition.value,
            charset: type.parameters["charset"],
            transferEncoding: headers["content-transfer-encoding"],
            rawBody: children.isEmpty ? body : Data()
        )
    }

    /// Just the headers of a message, without reading the rest of it.
    static func headers(of data: Data) -> [String: String] { splitHeaders(data).headers }

    /// Splits at the first empty line. A part may start with one, meaning it has no headers.
    private static func splitHeaders(_ data: Data) -> (headers: [String: String], body: Data) {
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let newline = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            let next = newline < data.endIndex ? newline + 1 : data.endIndex
            let isEmpty = newline == lineStart || (newline == lineStart + 1 && data[lineStart] == 0x0D)
            if isEmpty || lineStart - data.startIndex > maxHeaderBytes {
                return (HeaderFields.parse(data[data.startIndex..<lineStart]), data[next...])
            }
            lineStart = next
        }
        return (HeaderFields.parse(data.prefix(maxHeaderBytes)), Data())
    }

    /// The content between "--boundary" lines. A missing last boundary (a cut-off file) is fine.
    private static func sections(of body: Data, boundary: String, limit: Int) -> [Data] {
        let marker = Data("--\(boundary)".utf8)
        var found: [Data] = []
        var sectionStart: Data.Index?
        var lineStart = body.startIndex
        while lineStart < body.endIndex, found.count < limit {
            let newline = body[lineStart...].firstIndex(of: 0x0A) ?? body.endIndex
            let next = newline < body.endIndex ? newline + 1 : body.endIndex
            if let isLast = boundaryLine(body[lineStart..<newline], marker: marker) {
                if let start = sectionStart { found.append(body[start..<trimLineEnd(body, from: start, to: lineStart)]) }
                sectionStart = isLast ? nil : next
                if isLast { return found }
            }
            lineStart = next
        }
        if let start = sectionStart, start < body.endIndex, found.count < limit { found.append(body[start...]) }
        return found
    }

    /// nil when the line isn't this boundary; true for the closing "--boundary--".
    private static func boundaryLine(_ line: Data, marker: Data) -> Bool? {
        guard line.first == UInt8(ascii: "-"), line.starts(with: marker) else { return nil }
        // Nothing but spaces may follow: "--abc" must not match a line "--abcdef".
        let rest = line.dropFirst(marker.count)
        let isSpace = { (byte: UInt8) in byte == 0x20 || byte == 0x09 || byte == 0x0D }
        if rest.allSatisfy(isSpace) { return false }
        return rest.starts(with: Data("--".utf8)) && rest.dropFirst(2).allSatisfy(isSpace) ? true : nil
    }

    /// The line break before a boundary belongs to the boundary, not to the content.
    private static func trimLineEnd(_ data: Data, from start: Data.Index, to end: Data.Index) -> Data.Index {
        var end = end
        if end > start, data[end - 1] == 0x0A { end -= 1 }
        if end > start, data[end - 1] == 0x0D { end -= 1 }
        return end
    }

    /// For a multipart that forgot to name its boundary: the first line starting with "--".
    private static func guessBoundary(_ body: Data) -> String? {
        for line in body.prefix(4_096).split(separator: 0x0A) where line.starts(with: Data("--".utf8)) {
            let name = String(decoding: line.dropFirst(2), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        return nil
    }
}
