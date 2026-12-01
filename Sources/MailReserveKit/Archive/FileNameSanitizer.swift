// FileNameSanitizer.swift — turns subjects and IMAP folder names into names that are safe on
// macOS, external drives and NAS shares (SMB), which reject more characters than macOS does.

import Foundation

public enum FileNameSanitizer {
    /// Characters SMB/Windows file systems reject, plus the path separators.
    private static let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]

    /// Most characters a subject slug keeps, and most UTF-8 bytes (names are limited to 255 bytes
    /// and emoji take four each).
    static let maxSlugCharacters = 60
    static let maxSlugBytes = 120

    /// "Re: Your receipt #42!" -> "Re-Your-receipt-#42!". Empty or missing -> "no-subject".
    /// Underscores become hyphens so `<date>_<slug>_<id>` splits unambiguously.
    public static func slug(_ subject: String?) -> String {
        let normalized = (subject ?? "").precomposedStringWithCanonicalMapping
        var result = ""
        var lastWasHyphen = false
        for character in normalized {
            let replaced = forbidden.contains(character) || character == "_" || character.isWhitespace
                || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            if replaced {
                if !lastWasHyphen && !result.isEmpty { result.append("-"); lastWasHyphen = true }
            } else {
                result.append(character)
                lastWasHyphen = false
            }
        }
        result = truncate(trimEdges(result, extra: "-"))
        result = trimEdges(result, extra: "-")
        return result.isEmpty ? "no-subject" : result
    }

    /// One folder-name component ("2025 Mail", "Q1"): keeps spaces for readability, replaces
    /// forbidden characters with "_", and never returns an empty or dot-only name.
    public static func pathComponent(_ name: String) -> String {
        var result = String(name.precomposedStringWithCanonicalMapping.map { character -> Character in
            let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            return forbidden.contains(character) || isControl ? "_" : character
        })
        result = trimEdges(result, extra: "")
        if result.isEmpty || result.allSatisfy({ $0 == "." }) { return "_" }
        return result
    }

    /// Trims whitespace and dots (SMB rejects trailing dots/spaces; a leading dot hides the file).
    private static func trimEdges(_ value: String, extra: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "." + extra))
        return value.trimmingCharacters(in: trimSet)
    }

    private static func truncate(_ value: String) -> String {
        var result = ""
        var bytes = 0
        for character in value.prefix(maxSlugCharacters) {
            let size = String(character).utf8.count
            guard bytes + size <= maxSlugBytes else { break }
            result.append(character)
            bytes += size
        }
        return result
    }
}
