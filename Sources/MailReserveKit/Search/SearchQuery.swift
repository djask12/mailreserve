// SearchQuery.swift — one description of a search, whoever makes it: the CLI now, the app's search box
// later. Only `SearchStore` turns it into SQL.
//
// What people type is never handed to SQLite as is: every word is quoted here, so a stray quote, "*"
// or "AND" can't cause an error or change what the search means.

import Foundation

public struct SearchQuery: Equatable, Sendable {
    public enum Sort: Equatable, Sendable {
        case newestFirst
        case bestMatch
    }

    /// Words that must all appear, anywhere in the email. "Words in quotes" must appear together.
    public var text: String
    /// Words that must all appear in the sender's name or address.
    public var sender: String
    /// The same for To, Cc and Bcc.
    public var recipient: String
    public var subject: String
    /// Received at or after this moment.
    public var after: Date?
    /// Received before this moment.
    public var before: Date?
    public var accountID: String?
    /// A folder's full name or a Gmail label; capital letters don't matter.
    public var folder: String?
    public var hasAttachment: Bool?
    /// Also match longer words starting with the last one in `text`, for searching while typing.
    public var lastWordMayBeIncomplete: Bool
    public var sort: Sort

    public init(
        text: String = "", sender: String = "", recipient: String = "", subject: String = "",
        after: Date? = nil, before: Date? = nil, accountID: String? = nil, folder: String? = nil,
        hasAttachment: Bool? = nil, lastWordMayBeIncomplete: Bool = false, sort: Sort = .newestFirst
    ) {
        self.text = text
        self.sender = sender
        self.recipient = recipient
        self.subject = subject
        self.after = after
        self.before = before
        self.accountID = accountID
        self.folder = folder
        self.hasAttachment = hasAttachment
        self.lastWordMayBeIncomplete = lastWordMayBeIncomplete
        self.sort = sort
    }

    enum Match: Equatable {
        /// No words given: only dates, folders and so on decide.
        case everything
        /// Something was typed, but nothing in it can be searched for ("***").
        case nothing
        /// An FTS5 expression.
        case expression(String)
    }

    var match: Match {
        var parts: [String] = []
        for (column, value) in [(nil, text), ("sender", sender), ("recipients", recipient), ("subject", subject)] {
            guard !value.allSatisfy(\.isWhitespace) else { continue }
            var terms = Self.terms(value)
            if terms.isEmpty { return .nothing }
            if column == nil, lastWordMayBeIncomplete, value.last?.isWhitespace == false, value.last != "\"",
               value.split(whereSeparator: \.isWhitespace).last?.count ?? 0 >= 2 {  // one letter starts too many words
                terms[terms.count - 1] += "*"
            }
            let all = terms.joined(separator: " AND ")
            parts.append(column.map { "\($0) : (\(all))" } ?? "(\(all))")
        }
        return parts.isEmpty ? .everything : .expression(parts.joined(separator: " AND "))
    }

    /// Splits into words and "quoted phrases", each quoted for FTS5. A missing closing quote is fine.
    private static func terms(_ text: String) -> [String] {
        var terms: [String] = []
        // Every second piece is inside quotes. Curly quotes count: macOS types them by itself.
        let pieces = text.split(omittingEmptySubsequences: false) { $0 == "\"" || $0 == "“" || $0 == "”" }
        for (position, piece) in pieces.enumerated() {
            let isPhrase = position % 2 == 1
            for term in isPhrase ? [piece] : piece.split(whereSeparator: \.isWhitespace) {
                // FTS5 indexes only letters and digits; a term without any would match nothing.
                guard term.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                terms.append("\"\(term.replacingOccurrences(of: "\0", with: " "))\"")
            }
        }
        return terms
    }
}
