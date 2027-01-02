// SearchFilters.swift — what's in the main window's search bar: the words typed and the filters, and how
// they become a search. The mailbox chosen in the sidebar narrows a search down too.

import Foundation
import MailReserveKit

struct SearchFilters: Equatable, Sendable {
    /// Something that narrows the search down, shown as a small button that removes it.
    enum Chip: Hashable, Sendable {
        case mailbox, sender, since, until, attachment
    }

    var text = ""
    var sender = ""
    /// The first and the last day, both included.
    var since: Date?
    var until: Date?
    var onlyWithAttachment = false
    var sort = SearchQuery.Sort.newestFirst

    /// False means: just browse the mailbox.
    var isActive: Bool { hasText || !chips.isEmpty }

    var hasText: Bool { !text.allSatisfy(\.isWhitespace) }

    var chips: [Chip] {
        var chips: [Chip] = []
        if !sender.allSatisfy(\.isWhitespace) { chips.append(.sender) }
        if since != nil { chips.append(.since) }
        if until != nil { chips.append(.until) }
        if onlyWithAttachment { chips.append(.attachment) }
        return chips
    }

    func title(of chip: Chip) -> String {
        func day(_ date: Date?) -> String { date?.formatted(date: .abbreviated, time: .omitted) ?? "" }
        switch chip {
        case .mailbox: return ""  // BrowserModel knows its name
        case .sender: return "From: \(sender)"
        case .since: return "Since \(day(since))"
        case .until: return "Until \(day(until))"
        case .attachment: return "Has attachment"
        }
    }

    mutating func remove(_ chip: Chip) {
        switch chip {
        case .mailbox: break
        case .sender: sender = ""
        case .since: since = nil
        case .until: until = nil
        case .attachment: onlyWithAttachment = false
        }
    }

    func query(in mailbox: Mailbox, calendar: Calendar = .current) -> SearchQuery {
        var query = SearchQuery(text: text, sender: sender, lastWordMayBeIncomplete: true, sort: sort)
        query.after = since.map(calendar.startOfDay)
        // Up to the midnight that ends the last day.
        query.before = until.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
        if onlyWithAttachment { query.hasAttachment = true }
        switch mailbox {
        case .everything: break
        case .account(let id): query.accountID = id
        case .folder(let account, let name), .label(let account, let name): (query.accountID, query.folder) = (account, name)
        }
        return query
    }
}
