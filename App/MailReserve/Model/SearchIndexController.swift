// SearchIndexController.swift — keeps search up to date in the background: at launch, after each
// backup, and again at the schedule's regular check if something got in the way (the NAS was gone,
// another program was backing up). It stops while a backup runs, so the backup has the disk to itself.
//
// The first time, this reads the whole archive, which can take hours on a NAS. It carries on from
// where it was after the app quits.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class SearchIndexController {
    /// How far it is, while it's working; nil otherwise.
    private(set) var progress: SearchProgress?

    private let environment: AppEnvironment
    private let coordinator: BackupCoordinator
    private var work: Task<Void, Never>?
    /// The last problem written to the activity log, so it's written once and not every 15 minutes.
    private var loggedProblem: String?

    init(environment: AppEnvironment, coordinator: BackupCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
    }

    /// Starts indexing whatever is missing. Does nothing while already at it or during a backup.
    func start() {
        guard work == nil, !coordinator.isRunning else { return }
        work = Task {
            await run()
            progress = nil
            work = nil
        }
    }

    /// Stops after the files being read right now.
    func stop() { work?.cancel() }

    func waitUntilFinished() async { await work?.value }

    private func run() async {
        guard let config = try? environment.configStore.load() else { return }
        let support = environment.supportDirectory
        let (updates, continuation) = AsyncStream.makeStream(of: SearchProgress.self, bufferingPolicy: .bufferingNewest(1))
        // Detached: this is file and database work, which must not run on the main thread.
        let indexing = Task.detached(priority: .utility) {
            defer { continuation.finish() }
            guard case .ready(let archive) = try SearchArchive.open(config: config, supportDirectory: support) else { return }
            let indexer = SearchIndexer(archive: archive)
            guard try !indexer.pending().isEmpty else { return }
            // Keeps macOS from slowing the app down, but lets the Mac go to sleep as usual.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Preparing search")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            _ = try await indexer.run { continuation.yield($0) }
        }
        await withTaskCancellationHandler {
            for await update in updates { progress = update }
            do {
                try await indexing.value
                loggedProblem = nil
            } catch {
                let problem = "Couldn't prepare search: \(error)"
                if problem != loggedProblem { environment.activityLog.write(problem, at: environment.now()) }
                loggedProblem = problem
            }
        } onCancel: {
            indexing.cancel()
        }
    }
}
