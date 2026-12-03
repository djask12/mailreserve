// BackupProgress.swift — live updates from a running backup, for whoever is watching: the CLI prints
// the main steps, the app shows a status line such as "INBOX: 1,200 of 48,000".
// Updates never contain passwords, subjects or message bodies.

public enum BackupProgress: Equatable, Sendable, CustomStringConvertible {
    /// Logging in to the account's server.
    case connecting(account: String, host: String)
    /// Starting folder `position` of `count` (1-based); the server shows `onServer` messages in it.
    case folder(account: String, name: String, position: Int, count: Int, onServer: Int)
    /// `done` of the folder's `total` new messages have been handled (after each batch).
    case downloaded(account: String, folder: String, done: Int, total: Int)
    /// A temporary problem; the account continues after a wait.
    case retrying(account: String, message: String)

    /// True for frequent, detailed updates (per folder and per batch) that a terminal doesn't need.
    public var isDetail: Bool {
        switch self {
        case .folder, .downloaded: return true
        case .connecting, .retrying: return false
        }
    }

    public var description: String {
        switch self {
        case .connecting(let account, let host):
            return "\(account): connecting to \(host)..."
        case .folder(let account, let name, let position, let count, let onServer):
            return "\(account): \(name) (folder \(position) of \(count), \(onServer) on the server)"
        case .downloaded(let account, let folder, let done, let total):
            return "\(account) / \(folder): \(done) of \(total) new messages"
        case .retrying(_, let message):
            return message
        }
    }
}
