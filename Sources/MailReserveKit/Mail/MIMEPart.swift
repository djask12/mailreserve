// MIMEPart.swift — one piece of an email: a text, an image, an attached file, or a container
// ("multipart/...") holding more pieces. Content is decoded only when asked for.

import Foundation

public struct MIMEPart: Sendable {
    /// Lowercased, e.g. "text/html". "text/plain" when the email doesn't say.
    public let contentType: String
    /// The attachment's name as the sender wrote it. Untrusted: clean it before using it as a file name.
    public let fileName: String?
    /// For images shown inside the HTML (`cid:` links), without the angle brackets.
    public let contentID: String?
    /// The pieces inside a multipart; empty for anything else.
    public let children: [MIMEPart]

    let disposition: String
    let charset: String?
    let transferEncoding: String?
    /// The still-encoded content: a slice of the whole message, so nothing is copied.
    let rawBody: Data

    /// The most encoded text read from one part. Real messages are far smaller; this stops a pasted
    /// 30 MB log from taking over the index.
    static let textLimit = 5_000_000

    public var isMultipart: Bool { contentType.hasPrefix("multipart/") }

    /// The content with base64 or quoted-printable undone.
    public func decodedData() -> Data {
        TransferEncoding.decode(rawBody, name: transferEncoding)
    }

    /// The content as text, for text parts.
    public func decodedText() -> String {
        let bytes = TransferEncoding.decode(rawBody.prefix(Self.textLimit), name: transferEncoding)
        return BodyCharset.decode(bytes, charset: charset ?? (contentType == "text/html" ? Self.htmlCharset(bytes) : nil))
    }

    /// True for the message itself (plain text or HTML), not an attached text file.
    var isBodyText: Bool {
        (contentType == "text/plain" || contentType == "text/html") && disposition != "attachment" && fileName == nil
    }

    /// An image the HTML might show by its Content-ID.
    var mayBeInlineImage: Bool {
        contentType.hasPrefix("image/") && contentID != nil && disposition != "attachment"
    }

    /// The charset in an HTML page's own <meta> tag, used when the email headers don't name one.
    private static func htmlCharset(_ bytes: Data) -> String? {
        let start = String(decoding: bytes.prefix(2_048), as: UTF8.self).lowercased()
        guard let found = start.range(of: "charset=") else { return nil }
        let name = start[found.upperBound...].drop { $0 == "\"" || $0 == "'" }
            .prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return name.isEmpty ? nil : String(name)
    }
}
