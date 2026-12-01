// TemporaryDirectory.swift — a fresh, empty folder per test, deleted afterwards.

import Foundation

public final class TemporaryDirectory {
    public let url: URL

    public init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailReserveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Names of everything under the folder, relative to it, sorted.
    public func relativeContents() -> [String] {
        let base = url.standardizedFileURL.path + "/"
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        return (enumerator?.compactMap { ($0 as? URL)?.standardizedFileURL.path } ?? [])
            .map { $0.hasPrefix(base) ? String($0.dropFirst(base.count)) : $0 }
            .sorted()
    }
}
