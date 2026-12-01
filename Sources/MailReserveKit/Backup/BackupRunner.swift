// BackupRunner.swift — one complete backup run: check the destination, open the archive and its
// local index, then sync each account in turn, recording the run and writing a log.
//
// Outcomes per account:
//   - synced (possibly with some messages to retry next time);
//   - paused by the provider (it kept saying "try again later"): the next run continues;
//   - failed (bad password, unreachable server, ...): recorded, and other accounts still run.

import Foundation

public enum BackupError: Error, Equatable, CustomStringConvertible {
    case noDestination
    case destinationUnavailable(DestinationStatus)
    case noAccounts
    case unknownAccount(String)

    public var description: String {
        switch self {
        case .noDestination: return "No backup folder is set. Choose one first."
        case .destinationUnavailable(let status): return status.message
        case .noAccounts: return "No accounts are set up yet."
        case .unknownAccount(let email): return "No account named \(email)."
        }
    }
}

public struct AccountOutcome: Equatable, Sendable {
    public enum Result: Equatable, Sendable {
        case synced
        case pausedByProvider(String)
        case failed(String)
    }

    public var email: String
    public var result: Result
    public var report: AccountSyncReport?
}

public struct BackupReport: Equatable, Sendable {
    public var runID: Int64
    public var status: RunStatus
    public var accounts: [AccountOutcome]
    public var logFile: URL?

    public var messagesAdded: Int { accounts.reduce(0) { $0 + ($1.report?.added ?? 0) } }
}

public struct BackupRunner: Sendable {
    /// Builds the IMAP service for an account and its password (tests substitute fakes).
    public typealias ServiceFactory = @Sendable (AccountConfig, String) -> any IMAPService

    public let config: AppConfig
    public let credentials: any CredentialStore
    /// Where local indexes live (normally ~/Library/Application Support/MailReserve).
    public let supportDirectory: URL
    public let makeService: ServiceFactory
    let now: @Sendable () -> Date

    public init(
        config: AppConfig, credentials: any CredentialStore, supportDirectory: URL,
        makeService: @escaping ServiceFactory = { account, password in
            NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email, password: password))
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.config = config
        self.credentials = credentials
        self.supportDirectory = supportDirectory
        self.makeService = makeService
        self.now = now
    }

    /// Backs up `only` the named accounts, or all of them.
    public func run(only emails: [String]? = nil) async throws -> BackupReport {
        let accounts = try selectAccounts(emails)
        guard let destination = config.destination else { throw BackupError.noDestination }
        let root = URL(fileURLWithPath: destination, isDirectory: true)
        let status = DestinationCheck.check(root)
        guard status.isReady else { throw BackupError.destinationUnavailable(status) }

        let marker = try ArchiveMarker.openOrCreate(at: root)
        let index = try IndexStore(url: marker.indexURL(supportDirectory: supportDirectory))
        let engine = SyncEngine(index: index, layout: ArchiveLayout(root: root), now: now)
        let log = RunLog(directory: root.appendingPathComponent("logs", isDirectory: true), startedAt: now())
        let runID = try index.startRun(now: now())
        log.write("Backup started: \(accounts.count) account(s) to \(root.path)")

        var outcomes: [AccountOutcome] = []
        for account in accounts {
            let outcome = await backUp(account, engine: engine, log: log)
            for message in outcome.errorMessages {
                try index.recordError(runID: runID, accountID: account.id, folder: nil, message: message, now: now())
            }
            outcomes.append(outcome.value)
        }

        let runStatus: RunStatus
        if outcomes.contains(where: { if case .pausedByProvider = $0.result { return true } else { return false } }) {
            runStatus = .pausedByProvider
        } else if outcomes.contains(where: { $0.result != .synced || ($0.report?.failed ?? 0) > 0 || !($0.report?.errors.isEmpty ?? true) }) {
            runStatus = .completedWithErrors
        } else {
            runStatus = .succeeded
        }
        let added = outcomes.reduce(0) { $0 + ($1.report?.added ?? 0) }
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

    private func backUp(_ account: AccountConfig, engine: SyncEngine, log: RunLog) async -> (value: AccountOutcome, errorMessages: [String]) {
        log.write("\(account.email): connecting to \(account.endpoint.host)")
        let password: String
        do {
            guard let stored = try credentials.password(for: account.email) else {
                let message = "No app password saved for \(account.email)."
                log.write("\(account.email): \(message)")
                return (AccountOutcome(email: account.email, result: .failed(message), report: nil), [message])
            }
            password = stored
        } catch {
            let message = "Couldn't read the app password: \(error)"
            log.write("\(account.email): \(message)")
            return (AccountOutcome(email: account.email, result: .failed(message), report: nil), [message])
        }

        do {
            let report = try await makeService(account, password).withSession { session in
                try await engine.sync(account: account, session: session)
            }
            for folder in report.folders {
                log.write("\(account.email) / \(folder.name): \(folder.exists) on server, \(folder.added) new, \(folder.linked) already archived, \(folder.removed) no longer in this folder, \(folder.failed) to retry")
            }
            log.write("\(account.email): \(report.added) new, \(report.deletedOnServer) newly deleted on the server (kept in the archive)")
            report.warnings.forEach { log.write("\(account.email): warning: \($0)") }
            report.errors.forEach { log.write("\(account.email): error: \($0)") }
            return (AccountOutcome(email: account.email, result: .synced, report: report), report.errors)
        } catch IMAPError.throttled(let text) {
            let message = "\(account.email) asked MailReserve to try again later (\(text)). The next run continues from here."
            log.write(message)
            return (AccountOutcome(email: account.email, result: .pausedByProvider(text), report: nil), [message])
        } catch {
            let message = "\(account.email): \(error)"
            log.write(message)
            return (AccountOutcome(email: account.email, result: .failed(String(describing: error)), report: nil), [message])
        }
    }
}
