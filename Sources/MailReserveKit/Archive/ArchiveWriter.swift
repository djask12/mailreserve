// ArchiveWriter.swift — writes one message to the archive without ever leaving a half-written
// .eml or overwriting an existing one.
//
// Order of operations (the crash-safety contract):
//   1. stream bytes into "<name>.eml.partial" next to the final file;
//   2. fsync, so the bytes are on disk (or on the NAS) before anything points at them;
//   3. rename to "<name>.eml" — a rename within one folder is atomic;
//   4. only then does the caller record the message in the index.
// A crash before step 3 leaves only a .partial, which `removeStalePartials` cleans up. A crash
// between steps 3 and 4 leaves a finished file the index doesn't know about; the next run asks
// for the same deterministic name, finds that file with the same size, and adopts it.

import Foundation

public enum ArchiveWriterError: Error, Equatable, CustomStringConvertible {
    case sizeMismatch(expected: Int, written: Int)

    public var description: String {
        switch self {
        case .sizeMismatch(let expected, let written):
            return "The server announced \(expected) bytes but sent \(written); the message was not saved."
        }
    }
}

public enum ArchiveWriteResult: Equatable, Sendable {
    /// A new file was written at this URL.
    case written(URL)
    /// An identical-size file was already there (left by an interrupted run) and was kept.
    case adoptedExisting(URL)
    /// A different file already had the name, so this one got a numbered suffix ("-2").
    case writtenWithSuffix(URL)

    public var url: URL {
        switch self {
        case .written(let url), .adoptedExisting(let url), .writtenWithSuffix(let url): return url
        }
    }
}

/// A message being written. Append bytes as they stream in, then `commit` or `discard`.
public final class PendingArchiveFile {
    /// Where `commit(expectedSize:)` puts the file; nil for a staging file whose destination is
    /// only known once the message has fully arrived (see `commit(to:expectedSize:)`).
    public let finalURL: URL?
    public let partialURL: URL
    public private(set) var bytesWritten = 0
    private var handle: FileHandle?

    init(partialURL: URL, finalURL: URL?) throws {
        self.finalURL = finalURL
        self.partialURL = partialURL
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: partialURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A leftover .partial for this name is from a crashed run; start fresh.
        try? fileManager.removeItem(at: partialURL)
        guard fileManager.createFile(atPath: partialURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partialURL.path])
        }
        handle = try FileHandle(forWritingTo: partialURL)
    }

    deinit {
        // Never committed: close and remove the partial file.
        if handle != nil { discard() }
    }

    public func append<D: DataProtocol>(_ bytes: D) throws {
        guard let handle else { return }
        try handle.write(contentsOf: bytes)
        bytesWritten += bytes.count
    }

    /// Finishes the file at the URL given to `ArchiveWriter.begin(at:)`. `expectedSize` is the size
    /// the server announced; a mismatch means a truncated download and nothing is saved.
    public func commit(expectedSize: Int? = nil) throws -> ArchiveWriteResult {
        guard let finalURL else { preconditionFailure("a staging file needs commit(to:)") }
        return try commit(to: finalURL, expectedSize: expectedSize)
    }

    /// Finishes the file at `finalURL`, which must be on the same volume as the staging file so
    /// the move is an atomic rename.
    public func commit(to finalURL: URL, expectedSize: Int? = nil) throws -> ArchiveWriteResult {
        guard let handle else { preconditionFailure("commit called twice") }
        try handle.synchronize()
        try handle.close()
        self.handle = nil
        let fileManager = FileManager.default

        if let expectedSize, expectedSize != bytesWritten {
            try? fileManager.removeItem(at: partialURL)
            throw ArchiveWriterError.sizeMismatch(expected: expectedSize, written: bytesWritten)
        }

        try fileManager.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Try the plain name first, then "-2", "-3", ... Never overwrite an existing file.
        var suffix = 1
        while true {
            let candidate = suffix == 1 ? finalURL : Self.url(finalURL, suffix: suffix)
            if !fileManager.fileExists(atPath: candidate.path) {
                try fileManager.moveItem(at: partialURL, to: candidate)
                return suffix == 1 ? .written(candidate) : .writtenWithSuffix(candidate)
            }
            if Self.size(of: candidate) == bytesWritten {
                try fileManager.removeItem(at: partialURL)
                return .adoptedExisting(candidate)
            }
            suffix += 1
        }
    }

    /// Abandons the message and removes the partial file.
    public func discard() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: partialURL)
    }

    static func url(_ url: URL, suffix: Int) -> URL {
        let base = url.deletingPathExtension()
        return base.deletingLastPathComponent()
            .appendingPathComponent("\(base.lastPathComponent)-\(suffix)")
            .appendingPathExtension(url.pathExtension)
    }

    static func size(of url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }
}

public struct ArchiveWriter: Sendable {
    public init() {}

    /// Starts a message whose final location is already known; the partial file sits next to it.
    public func begin(at finalURL: URL) throws -> PendingArchiveFile {
        try PendingArchiveFile(partialURL: finalURL.appendingPathExtension("partial"), finalURL: finalURL)
    }

    /// Starts a message whose final location isn't known yet. `partialURL` must end in
    /// ".eml.partial" (so crash cleanup finds it) and be on the archive's volume.
    public func begin(partialURL: URL) throws -> PendingArchiveFile {
        try PendingArchiveFile(partialURL: partialURL, finalURL: nil)
    }

    /// Deletes leftover "*.eml.partial" files under `directory` (from crashed runs) and returns how
    /// many were removed. Only ever deletes .partial files: finished .eml files are never touched.
    @discardableResult
    public func removeStalePartials(under directory: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for case let url as URL in enumerator where url.lastPathComponent.hasSuffix(".eml.partial") {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}
