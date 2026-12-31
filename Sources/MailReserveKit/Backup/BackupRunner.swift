// BackupRunner.swift — one complete backup run: check the destination, open the archive and its
// local index, then sync each account in turn, recording the run and writing a log.
//
// Temporary problems (throttling, dropped connections) are retried with growing waits (see
// RetryPolicy); each retry reconnects and the engine resumes from where it got to. Only retries in a
// row count towards the limit: Yahoo ends every session after an hour, so a big mailbox needs many
// connections, and a drop after saving mail is normal.
//
// Outcomes per account:
//   - synced (possibly with some messages to retry next time);
//   - paused by the provider (it kept saying "try again later"): the next run continues;
//   - failed (bad password, unreachable server, ...): recorded, and other accounts still run;
//   - stopped: the task running the backup was cancelled (the app's Stop button). The run ends
//     there, after the current batch; everything saved so far is kept and the next run continues.
// A lock file stops two runs from writing to the same archive at once.

import Foundation

public enum BackupError: Error, Equatable, CustomStringConvertible {
    case noDestination
    case destinationUnavailable(DestinationStatus)
    case noAccounts
    case unknownAccount(String)
    case alreadyRunning(String)

    public var description: String {
        switch self {
        case .noDestination: return "No backup folder is set. Choose one first."
        case .destinationUnavailable(let status): return status.message
        case .noAccounts: return "No accounts are set up yet."
        case .unknownAccount(let email): return "No account named \(email)."
        case .alreadyRunning(let details): return details
        }
    }
}

public struct AccountOutcome: Equatable, Sendable {
    public enum Result: Equatable, Sendable {
        case synced
        case pausedByProvider(String)
        case failed(String)
        case stopped
    }

    public var email: String
    public var result: Result
    /// The last complete sync, if one finished.
    public var report: AccountSyncReport?
    /// New messages archived in this run, counted from the index (includes messages saved during
    /// attempts that were later interrupted).
    public var messagesAdded: Int
    /// How many times the account was retried after a temporary problem.
    public var retries: Int
}

public struct BackupReport: Equatable, Sendable {
    public var runID: Int64
    public var status: RunStatus
    public var accounts: [AccountOutcome]
    public var logFile: URL?

    public var messagesAdded: Int { accounts.reduce(0) { $0 + $1.messagesAdded } }
}

public struct BackupRunner: Sendable {
    /// Builds the IMAP service for an account and its password (tests substitute fakes).
    public typealias ServiceFactory = @Sendable (AccountConfig, String) -> any IMAPService

    public let config: AppConfig
    public let credentials: any CredentialStore
    /// Where local indexes live (normally ~/Library/Application Support/MailReserve).
    public let supportDirectory: URL
    public let makeService: ServiceFactory
    public let retryPolicy: RetryPolicy
    /// Waits between retries (tests pass one that returns at once).
    let sleep: @Sendable (Duration) async throws -> Void
    /// Live updates for whoever is watching (the CLI prints the main ones, the app shows them all).
    let progress: @Sendable (BackupProgress) -> Void
    let now: @Sendable () -> Date

    public init(
        config: AppConfig, credentials: any CredentialStore, supportDirectory: URL,
        makeService: @escaping ServiceFactory = { account, password in
            NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email, password: password))
        },
        retryPolicy: RetryPolicy = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        progress: @escaping @Sendable (BackupProgress) -> Void = { _ in },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.config = config
        self.credentials = credentials
        self.supportDirectory = supportDirectory
        self.makeService = makeService
        self.retryPolicy = retryPolicy
        self.sleep = sleep
        self.progress = progress
        self.now = now
    }

    /// Backs up `only` the named accounts, or all of them.
    public func run(only emails: [String]? = nil) async throws -> BackupReport {
        let accounts = try selectAccounts(emails)
        guard let destination = config.destination else { throw BackupError.noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        let status = DestinationCheck.check(root)
        guard status.isReady else { throw BackupError.destinationUnavailable(status) }

        let lock: ArchiveLock
        do {
            lock = try ArchiveLock.acquire(at: root, now: now())
        } catch let error as ArchiveLockError {
            throw BackupError.alreadyRunning(error.description)
        }
        defer { lock.release() }

        let marker = try ArchiveMarker.openOrCreate(at: root)
        let index = try IndexStore(url: marker.indexURL(supportDirectory: supportDirectory))
        var engine = SyncEngine(index: index, layout: ArchiveLayout(root: root), now: now)
        engine.progress = progress
        let log = RunLog(directory: root.appendingPathComponent("logs", isDirectory: true), startedAt: now())
        let runID = try index.startRun(now: now())
        log.write("Backup started: \(accounts.count) account(s) to \(root.path)")

        var outcomes: [AccountOutcome] = []
        for account in accounts {
            if Task.isCancelled { break }
            let outcome = await backUp(account, engine: engine, index: index, log: log, lock: lock)
            for message in outcome.errorMessages {
                try index.recordError(runID: runID, accountID: account.id, folder: nil, message: message, now: now())
            }
            outcomes.append(outcome.value)
            // Stopped: leave the remaining accounts for the next run.
            if outcome.value.result == .stopped { break }
        }

        let runStatus: RunStatus
        if Task.isCancelled || outcomes.contains(where: { $0.result == .stopped }) {
            runStatus = .stopped
        } else if outcomes.contains(where: { if case .pausedByProvider = $0.result { return true } else { return false } }) {
            runStatus = .pausedByProvider
        } else if outcomes.contains(where: { $0.result != .synced || ($0.report?.failed ?? 0) > 0 || !($0.report?.errors.isEmpty ?? true) }) {
            runStatus = .completedWithErrors
        } else {
            runStatus = .succeeded
        }
        let added = outcomes.reduce(0) { $0 + $1.messagesAdded }
        try index.finishRun(runID, status: runStatus, messagesAdded: added, now: now())
        log.write("Backup finished: \(runStatus.rawValue), \(added) new message(s)")
        return BackupReport(runID: runID, status: runStatus, accounts: outcomes, logFile: log.fileURL)
    }

    private func selectAccounts(_ emails: [String]?) throws -> [AccountConfig] {
        guard !config.accounts.isEmpty else { throw BackupError.noAccounts }
        guard let emails else { return config.accounts }
        return try emails.map { email in
            guard let account = config.account(email) else { throw BackupError.unknownAccount(email) }
            return account
        }
    }

    private func backUp(_ account: AccountConfig, engine: SyncEngine, index: IndexStore, log: RunLog, lock: ArchiveLock) async -> (value: AccountOutcome, errorMessages: [String]) {
        log.write("\(account.email): connecting to \(account.endpoint.host)")
        progress(.connecting(account: account.email, host: account.endpoint.host))
        let before = (try? index.messageCount(accountID: account.id)) ?? 0
        func outcome(_ result: AccountOutcome.Result, _ report: AccountSyncReport?, retries: Int) -> AccountOutcome {
            let after = (try? index.messageCount(accountID: account.id)) ?? before
            return AccountOutcome(email: account.email, result: result, report: report, messagesAdded: max(after - before, 0), retries: retries)
        }

        let password: String
        do {
            guard let stored = try credentials.password(for: account.email) else {
                let message = "No app password saved for \(account.email)."
                log.write("\(account.email): \(message)")
                return (outcome(.failed(message), nil, retries: 0), [message])
            }
            password = stored
        } catch {
            let message = "Couldn't read the app password: \(error)"
            log.write("\(account.email): \(message)")
            return (outcome(.failed(message), nil, retries: 0), [message])
        }

        var retries = 0  // in total, for the report
        var attempt = 0  // in a row without progress, for the limit and the length of the wait
        var gains = ProgressMark(index: index, accountID: account.id)
        while true {
            // Before connecting: disk work during a session would leave the connection silent.
            engine.removeLeftovers(account: account)
            lock.renew(now: now())
            do {
                let report = try await makeService(account, password).withSession { session in
                    try await engine.sync(account: account, session: session)
                }
                for folder in report.folders {
                    log.write("\(account.email) / \(folder.name): \(folder.exists) on server, \(folder.added) new, \(folder.linked) already archived, \(folder.removed) no longer in this folder, \(folder.failed) to retry")
                }
                for folder in report.missingFolders {
                    log.write("\(account.email) / \(folder): no longer on the server; its emails stay in the backup")
                }
                report.warnings.forEach { log.write("\(account.email): warning: \($0)") }
                report.errors.forEach { log.write("\(account.email): error: \($0)") }
                let result = outcome(.synced, report, retries: retries)
                log.write("\(account.email): \(result.messagesAdded) new, \(report.deletedOnServer) newly deleted on the server (kept in the archive)")
                return (result, report.errors)
            } catch {
                // Stop button. A cancelled connection may surface as another error, so the task's
                // own state decides.
                if error is CancellationError || Task.isCancelled {
                    log.write("\(account.email): stopped.")
                    return (outcome(.stopped, nil, retries: retries), [])
                }
                // Temporary problem with retries left: wait, reconnect, resume.
                let kind = TransientError.classify(error)
                // Not for throttling: a server asking us to slow down gets ever longer waits.
                if gains.advance(), kind == .network { attempt = 0 }
                if let kind, attempt < retryPolicy.maxRetries {
                    retries += 1
                    attempt += 1
                    let wait = retryPolicy.delay(for: kind, attempt: attempt)
                    let reason = kind == .throttled ? "the server asked MailReserve to slow down" : "the connection was lost"
                    let message = "\(account.email): \(reason). Waiting \(wait.spokenLength), then continuing (retry \(attempt) of \(retryPolicy.maxRetries))."
                    log.write("\(message) [\(error)]")
                    progress(.retrying(account: account.email, message: message))
                    do {
                        try await sleep(wait)
                        continue
                    } catch {
                        // Only cancellation interrupts the wait.
                        log.write("\(account.email): stopped while waiting to retry.")
                        return (outcome(.stopped, nil, retries: retries), [])
                    }
                }
                if case IMAPError.throttled(let text) = error {
                    let message = "\(account.email) asked MailReserve to try again later (\(text)). The next run continues from here."
                    log.write(message)
                    return (outcome(.pausedByProvider(text), nil, retries: retries), [message])
                }
                let message = "\(account.email): \(error)"
                log.write(message)
                return (outcome(.failed(String(describing: error)), nil, retries: retries), [message])
            }
        }
    }
}

/// Remembers the most mail an account has had in the index during this run, to tell whether a
/// connection got anywhere before it dropped. Only a new high counts, so a server that keeps dropping
/// can't be retried forever: the counts can't pass what the mailbox holds.
private struct ProgressMark {
    let index: IndexStore
    let accountID: String
    private var messages: Int
    private var links: Int

    init(index: IndexStore, accountID: String) {
        self.index = index
        self.accountID = accountID
        messages = (try? index.messageCount(accountID: accountID)) ?? 0
        links = (try? index.linkCount(accountID: accountID)) ?? 0
    }

    /// Updates the high-water marks; true if either rose.
    mutating func advance() -> Bool {
        let nowMessages = (try? index.messageCount(accountID: accountID)) ?? messages
        let nowLinks = (try? index.linkCount(accountID: accountID)) ?? links
        defer {
            messages = max(messages, nowMessages)
            links = max(links, nowLinks)
        }
        return nowMessages > messages || nowLinks > links
    }
}
