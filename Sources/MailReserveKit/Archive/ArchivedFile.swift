// ArchivedFile.swift — reads back what ArchiveLayout put into a message's path: account, folder, day
// and the short hash of its identity. Used to rebuild the index from the files.

import Foundation

struct ArchivedFile: Equatable, Sendable {
    /// Relative to the archive root.
    var path: String
    /// The account's folder, normally its lowercased email address.
    var accountDirectory: String
    /// The IMAP folder's path, cleaned up for the disk.
    var folderPath: [String]
    /// Noon (UTC) of the day the server received the message. The time isn't in the path.
    var day: Date
    /// `MessageIdentity.shortHash`.
    var shortHash: String
    var size: Int64 = 0
    var modifiedAt: Date?

    /// Nil for anything MailReserve didn't name, such as the copies a NAS keeps in "@eaDir" and "#recycle".
    init?(relativePath: String) {
        path = relativePath
        let parts = Self.split(path, at: "/")
        // <account>/<folder...>/<YYYY>/<MM>/<name>.eml
        guard parts.count >= 5, let name = parts.last, name.utf8.suffix(4).elementsEqual(".eml".utf8) else { return nil }
        accountDirectory = parts[0]
        guard accountDirectory.dropFirst().contains("@") else { return nil }
        // macOS paths have accents as separate characters; folder names from servers have them combined.
        folderPath = parts[1..<(parts.count - 3)].map(\.precomposedStringWithCanonicalMapping)

        // <YYYY-MM-DD>_<slug>_<hash>[-<number>]. Slugs never contain "_".
        let fields = Self.split(String(decoding: name.utf8.dropLast(4), as: UTF8.self), at: "_")
        guard fields.count == 3, let day = Self.noon(of: fields[0]) else { return nil }
        guard fields[0].hasPrefix("\(parts[parts.count - 3])-\(parts[parts.count - 2])-") else { return nil }
        self.day = day
        let hash = fields[2].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard hash[0].utf8.count == 8, hash[0].allSatisfy({ $0.isHexDigit }), hash.count == 1 || Int(hash[1]) != nil else { return nil }
        shortHash = String(hash[0])
    }

    /// Splits at every `separator` byte. Not `String.split`: spam subjects can start with invisible
    /// characters, which Swift counts as one character together with the "_" before them.
    private static func split(_ text: String, at separator: Unicode.Scalar) -> [String] {
        text.utf8.split(separator: UInt8(ascii: separator), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func noon(of day: String) -> Date? {
        let numbers = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.utf8.count == 10, numbers.count == 3, numbers[0].count == 4,
              let year = Int(numbers[0]), let month = Int(numbers[1]), let date = Int(numbers[2]) else { return nil }
        let components = DateComponents(year: year, month: month, day: date, hour: 12)
        guard (1...12).contains(month), (1...31).contains(date) else { return nil }
        return ArchiveLayout.utcCalendar.date(from: components)
    }

    /// Whether `date` is exactly noon UTC, as `day` always is.
    static func isNoon(_ date: Date) -> Bool {
        date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) == 43_200
    }

    static func isSameDay(_ first: Date, _ second: Date) -> Bool {
        ArchiveLayout.utcCalendar.isDate(first, inSameDayAs: second)
    }
}
