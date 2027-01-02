// AppEnvironment.swift — everything the app touches outside itself: config.json, the Keychain, mail
// servers, its support folder, the clock, background scheduling, the login item and notifications. The live one shares config.json and Keychain passwords
// with the `mailreserve` CLI; tests and UI tests use a sandboxed one in a temporary folder.

import Foundation
import MailReserveKit

struct AppEnvironment: Sendable {
    var configStore: ConfigStore
    /// Passwords for backups started by the user (Run now, Test connection). macOS may ask once
    /// before the app can read a password that the CLI saved.
    var credentials: any CredentialStore
    /// Passwords for scheduled backups: never shows a Keychain dialog, so a 2 a.m. backup can't hang
    /// waiting for a click. A refusal becomes an error saying how to allow access.
    var unattendedCredentials: any CredentialStore
    /// ~/Library/Application Support/MailReserve: config, local indexes, schedule state, activity log.
    var supportDirectory: URL
    var makeService: BackupRunner.ServiceFactory
    var retryPolicy: RetryPolicy
    var scheduleStateStore: ScheduleStateStore
    var activityLog: ActivityLog
    var now: @Sendable () -> Date
    /// Asks "is a backup due?" every 15 minutes and after the Mac wakes.
    var scheduler: any BackgroundScheduler
    /// "Open MailReserve at login".
    var loginItem: any LoginItem
    /// macOS notifications: "a scheduled backup hasn't run".
    var notifier: any Notifier
    /// Mail, the browser and Finder.
    var opener: any ExternalOpener
    /// Copies of emails opened in Mail, and of opened attachments. Emptied when the app starts and quits.
    var temporaryCopies: URL

    /// Adding, testing and removing accounts, exactly as `mailreserve account` does.
    var accountSetup: AccountSetup {
        AccountSetup(configStore: configStore, credentials: credentials, makeService: makeService)
    }

    /// The real thing: Application Support, the Keychain, real mail servers.
    static func live() throws -> AppEnvironment {
        let support = try SupportDirectory.url()
        return AppEnvironment(
            configStore: ConfigStore(fileURL: support.appendingPathComponent("config.json")),
            credentials: KeychainCredentialStore(),
            unattendedCredentials: KeychainCredentialStore(allowUserInteraction: false),
            supportDirectory: support,
            makeService: { account, password in
                NIOIMAPService(settings: IMAPConnectionSettings(endpoint: account.endpoint, username: account.email, password: password))
            },
            retryPolicy: .standard,
            scheduleStateStore: ScheduleStateStore(fileURL: support.appendingPathComponent("schedule-state.json")),
            activityLog: ActivityLog(fileURL: support.appendingPathComponent("activity.log")),
            now: { Date() },
            scheduler: SystemBackgroundScheduler(),
            loginItem: SystemLoginItem(),
            notifier: SystemNotifier(),
            opener: SystemOpener(),
            temporaryCopies: FileManager.default.temporaryDirectory.appendingPathComponent("MailReserve-opened", isDirectory: true)
        )
    }

    /// Everything inside `directory`, passwords in memory (one store for both kinds of backup), the
    /// given mail servers, a scheduler that only ticks when told to, a pretend login item and
    /// notifications that are only recorded. For tests and UI tests.
    static func sandboxed(
        in directory: URL,
        credentials: any CredentialStore = InMemoryCredentialStore(),
        makeService: @escaping BackupRunner.ServiceFactory,
        retryPolicy: RetryPolicy = .never,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> AppEnvironment {
        let support = directory.appendingPathComponent("support", isDirectory: true)
        return AppEnvironment(
            configStore: ConfigStore(fileURL: support.appendingPathComponent("config.json")),
            credentials: credentials,
            unattendedCredentials: credentials,
            supportDirectory: support,
            makeService: makeService,
            retryPolicy: retryPolicy,
            scheduleStateStore: ScheduleStateStore(fileURL: support.appendingPathComponent("schedule-state.json")),
            activityLog: ActivityLog(fileURL: support.appendingPathComponent("activity.log")),
            now: now,
            scheduler: ManualBackgroundScheduler(),
            loginItem: InMemoryLoginItem(),
            notifier: RecordingNotifier(),
            opener: RecordingOpener(),
            temporaryCopies: directory.appendingPathComponent("opened", isDirectory: true)
        )
    }
}
