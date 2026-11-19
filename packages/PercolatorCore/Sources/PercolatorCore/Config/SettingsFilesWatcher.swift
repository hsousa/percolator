import Foundation
import os

/// Watches files outside Percolator's own config that host settings read (#668: each CLI's settings file, for
/// `HostSettings.cliDefaults`): one FSEvents stream per parent folder, filtered to the files, one debounced `onChange`
/// per quiet window. `watch(_:)` sets the files: a folder already watched for the same names is kept, one refused
/// (missing, say) is tried again on the next call. Never waits on a stream's start (a stuck fseventsd must not hold a
/// resolve or the first Welcome): an edit before the stream runs shows on the next resolve.
actor SettingsFilesWatcher {
    private let watching: any FileWatching
    private let debouncer: Debouncer
    private var watched: [String: (handle: any FileWatchHandle, names: Set<String>)] = [:]
    private var stopped = false
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "settings")

    init(
        watching: any FileWatching, debounce: Duration = .milliseconds(200), clock: any Clock<Duration> = ContinuousClock(),
        onChange: @escaping @Sendable () async -> Void
    ) {
        self.watching = watching
        debouncer = Debouncer(delay: debounce, clock: clock, fire: onChange)
    }

    /// The folders with a live stream (for tests).
    var watchedFolders: Set<String> { Set(watched.keys) }

    /// Watches exactly `files` (absolute) from now on. Never suspends.
    func watch(_ files: [URL]) {
        guard !stopped else { return }
        let paths = Set(files.map { $0.standardizedFileURL.path })
        let folders = Dictionary(grouping: paths) { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
            .mapValues { Set($0.map { URL(fileURLWithPath: $0).lastPathComponent }) }
        for (folder, watch) in watched where folders[folder] != watch.names {
            watch.handle.stop()
            watched[folder] = nil
        }
        let debouncer = debouncer
        for (folder, names) in folders where watched[folder] == nil {
            let folderURL = URL(fileURLWithPath: folder, isDirectory: true)
            let canonical = folderURL.canonicalized.path
            let handle = watching.watch(folderURL, isRelevant: { path in
                let url = URL(fileURLWithPath: path)
                let parent = url.deletingLastPathComponent().path
                return names.contains(url.lastPathComponent) && (parent == folder || parent == canonical)
            }, onChange: { debouncer.poke() })
            guard handle.isWatching else {
                handle.stop()
                Self.logger.info("Couldn't watch \(folder, privacy: .public) yet: CLI defaults refresh on the next resolve")
                continue
            }
            watched[folder] = (handle, names)
        }
    }

    func stop() {
        stopped = true
        debouncer.stop()
        for watch in watched.values { watch.handle.stop() }
        watched = [:]
    }
}
