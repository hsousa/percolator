import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Watches the two repo config files (`.percolator.json`, `.percolator.local.json`), `.git/config` (remotes, #1411) and the resolved icon image
/// (`IconWatchPaths`), and the files its setup relies on (`SetupWatchPaths`, #1731), of every git project: one FSEvents stream per project root, filtered to those paths, debounced (each event restarts the window). `onChange` runs once
/// per quiet window; it refreshes the project's settings (a no-op for the daemon's own writes). A non-git project is watched only for its `.git` appearing (`SessionManager.adoptGitIfNeeded`). A stream FSEvents refuses is logged and dropped: no polling fallback, settings still
/// refresh on start and on requests.
/// With `onIdentityChange`, a second stream per project (git or not) reports changes of what its name and icon are read from
/// (`ProjectIdentityDetector.isSource`, #1729) after a longer quiet window: reading them again walks the folder.
actor ProjectConfigWatcher {
    private let watching: any FileWatching
    private let debounce: Duration
    private let clock: any Clock<Duration>
    private let onChange: @Sendable (ProjectID) async -> Void
    /// The resolved icon image per project (`ProjectSettingsService` keeps it current): an event on it counts too (#133).
    private let iconPaths: IconWatchPaths
    private let identityDebounce: Duration
    private let onIdentityChange: (@Sendable (ProjectID) async -> Void)?
    /// The files the project's setup relied on, and the ones it copies (#1731).
    private let setupPaths: SetupWatchPaths
    private var watches: [ProjectID: (handle: any FileWatchHandle, debouncer: Debouncer)] = [:]
    private var identityWatches: [ProjectID: (handle: any FileWatchHandle, debouncer: Debouncer)] = [:]
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "settings")

    init(
        watching: any FileWatching, debounce: Duration = .milliseconds(200), clock: any Clock<Duration> = ContinuousClock(),
        iconPaths: IconWatchPaths = IconWatchPaths(), setupPaths: SetupWatchPaths = SetupWatchPaths(), identityDebounce: Duration = .seconds(5),
        onIdentityChange: (@Sendable (ProjectID) async -> Void)? = nil, onChange: @escaping @Sendable (ProjectID) async -> Void
    ) {
        self.identityDebounce = identityDebounce
        self.onIdentityChange = onIdentityChange
        self.watching = watching
        self.debounce = debounce
        self.clock = clock
        self.iconPaths = iconPaths
        self.setupPaths = setupPaths
        self.onChange = onChange
    }

    /// The projects with a live stream (for tests).
    var watchedProjects: Set<ProjectID> { Set(watches.keys) }

    /// Starts watching `project`'s root and returns once the stream runs; nothing for a non-git project or one already
    /// watched.
    func watch(_ project: Project) async {
        guard watches[project.id] == nil else { return }
        let id = project.id, onChange = onChange
        let isGit = project.isGitRepository
        let debouncer = Debouncer(delay: debounce, clock: clock) { await onChange(id) }
        let rootURL = URL(fileURLWithPath: project.path, isDirectory: true).canonicalized
        let root = rootURL.path
        let iconPaths = iconPaths, setupPaths = setupPaths
        let handle = watching.watch(
            rootURL,
            isRelevant: {
                // A non-git project only waits for its `.git` to appear (it then becomes a git project).
                guard isGit else { return Self.isGitMarker($0, root: root) }
                return Self.isConfigFile($0, root: root) || Self.isRemoteConfig($0, root: root) || iconPaths.matches(id, eventPath: $0)
                    || setupPaths.matches(id, eventPath: $0)
            }, onChange: { debouncer.poke() })
        guard handle.isWatching else {
            handle.stop()
            debouncer.stop()
            Self.logger.error("Couldn't watch \(root, privacy: .public)'s config files: edits apply on the next refresh")
            return
        }
        watches[id] = (handle, debouncer)
        // The stream starts off this actor (#563): a refresh after this returns sees what came before; an edit fseventsd
        // drops from the young stream is caught by its rescans (#659).
        await handle.started()
        await watchIdentity(id, root: rootURL)
    }

    private func watchIdentity(_ id: ProjectID, root: URL) async {
        // Unwatched while the first stream started: nothing would stop this one.
        guard let onIdentityChange, watches[id] != nil, identityWatches[id] == nil else { return }
        let debouncer = Debouncer(delay: identityDebounce, clock: clock) { await onIdentityChange(id) }
        let iconPaths = iconPaths, path = root.path
        let handle = watching.watch(
            root, isRelevant: { ProjectIdentityDetector.isSource($0, root: path) || iconPaths.matches(id, eventPath: $0) },
            onChange: { debouncer.poke() })
        guard handle.isWatching else {
            handle.stop()
            debouncer.stop()
            return
        }
        identityWatches[id] = (handle, debouncer)
        await handle.started()
    }

    /// Stops watching the project; a change waiting out its debounce is dropped.
    func unwatch(_ id: ProjectID) {
        for watch in [watches.removeValue(forKey: id), identityWatches.removeValue(forKey: id)].compactMap(\.self) {
            watch.debouncer.stop()
            watch.handle.stop()
        }
    }

    func stopAll() {
        for id in Array(watches.keys) { unwatch(id) }
    }

    /// True for `<root>/.git` (a directory, or the file of a linked worktree).
    static func isGitMarker(_ path: String, root: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard url.lastPathComponent == ".git" else { return false }
        let parent = url.deletingLastPathComponent()
        return parent.path == root || parent.canonicalized.path == root
    }

    /// True for `<root>/.git/config` (the repository's remotes, #1411).
    static func isRemoteConfig(_ path: String, root: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let gitDirectory = url.deletingLastPathComponent()
        guard url.lastPathComponent == "config", gitDirectory.lastPathComponent == ".git" else { return false }
        let parent = gitDirectory.deletingLastPathComponent()
        return parent.path == root || parent.canonicalized.path == root
    }

    /// True for `.percolator.json`, `.percolator.local.json` or `.mcp.json` directly in `root`, or `.claude/settings.json` under it (a canonical path). The parent is
    /// compared as reported and, failing that, canonicalized (FSEvents and stored paths can differ on `/var` vs
    /// `/private/var`). Matching the final path also catches an editor's atomic save (temp file renamed over it) and a
    /// branch switch rewriting the file.
    static func isConfigFile(_ path: String, root: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent()
        func isRoot(_ url: URL) -> Bool { url.path == root || url.canonicalized.path == root }
        // The files `claude` loads unprompted are trust items too (#518): `<root>/.mcp.json`, `<root>/.claude/settings.json`.
        if name == "settings.json", parent.lastPathComponent == ".claude" { return isRoot(parent.deletingLastPathComponent()) }
        guard name == ConfigLoader.repositoryFileName || name == ConfigLoader.localFileName || name == ".mcp.json" else { return false }
        return isRoot(parent)
    }
}
