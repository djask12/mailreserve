// SyncReport.swift — what a sync did, per folder and per account, in terms a person can read.

public struct FolderSyncReport: Equatable, Sendable {
    public var name: String
    /// Messages the server reported in the folder.
    public var exists: Int
    /// New messages downloaded into the archive.
    public var added = 0
    /// Messages already in the archive (from another folder or an earlier run), linked without download.
    public var linked = 0
    /// Messages no longer in this folder on the server (moved elsewhere or deleted).
    public var removed = 0
    /// Messages that couldn't be saved this time; they're retried next run.
    public var failed = 0
    public var bytesAdded = 0
    /// Already-archived messages whose Gmail labels changed on the server and were updated in the index.
    public var labelsUpdated = 0
    /// The server renumbered the folder (UIDVALIDITY changed) and it was rescanned.
    public var uidValidityReset = false
    /// Every message was looked at, not just new ones: a first backup, a renumbered folder or a rebuilt index.
    var scannedFromStart = false
    public var warnings: [String] = []
    public var errors: [String] = []

    public init(name: String, exists: Int) {
        self.name = name
        self.exists = exists
    }
}

public struct AccountSyncReport: Equatable, Sendable {
    public var email: String
    public var folders: [FolderSyncReport] = []
    /// Messages newly flagged as deleted on the server: gone from every folder (files are kept).
    public var deletedOnServer = 0
    /// Folders with backed-up mail that were newly found to be gone from the server.
    public var missingFolders: [String] = []

    public init(email: String) {
        self.email = email
    }

    public var added: Int { folders.reduce(0) { $0 + $1.added } }
    public var linked: Int { folders.reduce(0) { $0 + $1.linked } }
    public var failed: Int { folders.reduce(0) { $0 + $1.failed } }
    public var bytesAdded: Int { folders.reduce(0) { $0 + $1.bytesAdded } }
    public var labelsUpdated: Int { folders.reduce(0) { $0 + $1.labelsUpdated } }
    public var warnings: [String] { folders.flatMap { folder in folder.warnings.map { "\(folder.name): \($0)" } } }
    public var errors: [String] { folders.flatMap { folder in folder.errors.map { "\(folder.name): \($0)" } } }
}
