// DestinationModel.swift — the Backup Folder tab: where the archive is, whether it's reachable now, and
// choosing a new folder. Preparing the folder is DestinationSetup's, the same as
// `mailreserve destination set`; the app also saves a bookmark (see DestinationBookmark).

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class DestinationModel {
    private(set) var path: String?
    private(set) var status: DestinationStatus?
    private(set) var isWorking = false
    /// Why the chosen folder couldn't be used.
    private(set) var error: String?

    private let environment: AppEnvironment
    private let onChange: @MainActor () -> Void

    init(environment: AppEnvironment, onChange: @escaping @MainActor () -> Void = {}) {
        self.environment = environment
        self.onChange = onChange
    }

    /// The folder's state in a sentence.
    var statusText: String {
        guard path != nil else { return "No backup folder chosen yet." }
        guard let status else { return "Checking..." }
        return status.isReady ? "Ready." : status.message
    }

    /// Reads the folder from config.json (following its bookmark if it moved) and checks it.
    func load() async {
        let store = environment.configStore
        // Off the main thread: checking a NAS folder can block while the share responds.
        let (config, status) = await Task.detached { () -> (AppConfig?, DestinationStatus?) in
            guard var config = try? store.load() else { return (nil, nil) }
            if let followed = DestinationBookmark.followed(config) {
                config = followed
                try? store.save(followed)
            }
            return (config, config.destination.map { DestinationCheck.check(URL(fileURLWithPath: $0, isDirectory: true)) })
        }.value
        path = config?.destination
        self.status = status
    }

    /// Makes `folder` the backup folder: creates it if needed, checks it can be written, marks it as
    /// an archive and saves it with a bookmark.
    func choose(_ folder: URL) async {
        isWorking = true
        error = nil
        defer { isWorking = false }
        let store = environment.configStore
        let result = await Task.detached { () -> Result<Void, Error> in
            Result {
                _ = try DestinationSetup.prepare(folder)
                var config = try store.load()
                config.setDestination(folder.path, bookmark: DestinationBookmark.make(for: folder))
                try store.save(config)
            }
        }.value
        if case .failure(let error) = result {
            self.error = String(describing: error)
        }
        await load()
        onChange()
    }
}
