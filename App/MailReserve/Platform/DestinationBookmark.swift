// DestinationBookmark.swift — remembers the backup folder with a macOS bookmark as well as its path.
//
// A path breaks when a NAS share comes back under a different name (macOS mounts it as
// "/Volumes/Share-1" if "/Volumes/Share" is taken) or when the folder is renamed. A bookmark still finds
// the folder then. Before each backup the app resolves the bookmark and, if the folder has moved, updates
// the path in config.json so the CLI follows too.
//
// The app isn't sandboxed, so these are ordinary bookmarks, not security-scoped ones. Resolving never
// shows a dialog (.withoutUI) and never mounts a share (.withoutMounting): an unmounted NAS must be
// skipped and logged, not connected to behind the user's back.

import Foundation
import MailReserveKit

enum DestinationBookmark {
    /// A bookmark for `folder`, or nil if macOS can't make one (the path alone still works).
    static func make(for folder: URL) -> Data? {
        try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Where the bookmark points now, and whether it should be saved again (macOS says it's stale).
    /// Nil when it can't be resolved, for example while the NAS share isn't mounted.
    static func resolve(_ bookmark: Data) -> (folder: URL, isStale: Bool)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &isStale
        ) else { return nil }
        return (url, isStale)
    }

    /// `config` with its destination updated to where the bookmark now points, or nil when nothing
    /// changed (no bookmark, it can't be resolved right now, or the folder is still at the saved path).
    static func followed(_ config: AppConfig) -> AppConfig? {
        guard let path = config.destination, let bookmark = config.destinationBookmark,
              let (folder, isStale) = resolve(bookmark) else { return nil }
        // Compare real paths: the temporary folder, for one, is reached through a symlink
        // (/var -> /private/var) and the bookmark resolves to the far side of it.
        let moved = canonical(folder) != canonical(URL(fileURLWithPath: path, isDirectory: true))
        guard moved || isStale else { return nil }
        var updated = config
        updated.setDestination(moved ? folder.path : path, bookmark: make(for: folder) ?? bookmark)
        return updated
    }

    private static func canonical(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
