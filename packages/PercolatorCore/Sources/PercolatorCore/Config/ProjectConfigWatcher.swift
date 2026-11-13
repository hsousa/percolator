import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Watches the two repo config files (`.percolator.json`, `.percolator.local.json`) and the resolved icon image
/// (`IconWatchPaths`) of every git project: one FSEvents stream per project root, filtered to those paths, debounced (each event restarts the window). `onChange` runs once
/// per quiet window; it refreshes the project's settings (a no-op for the daemon's own writes). Non-git projects have no
/// repo layers and aren't watched. A stream FSEvents refuses is logged and dropped: no polling fallback, settings still
/// refresh on start and on requests.
actor ProjectConfigWatcher {
    private let watching: any FileWatching
    private let debounce: Duration
    private let clock: any Clock<Duration>
    private let onChange: @Sendable (ProjectID) async -> Void
    /// The resolved icon image per project (`ProjectSettingsService` keeps it current): an event on it counts too (#133).
    private let iconPaths: IconWatchPaths
    private var watches: [ProjectID: (handle: any FileWatchHandle, debouncer: Debouncer)] = [:]
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "settings")

    init(
        watching: any FileWatching, debounce: Duration = .milliseconds(200), clock: any Clock<Duration> = ContinuousClock(),
        iconPaths: IconWatchPaths = IconWatchPaths(), onChange: @escaping @Sendable (ProjectID) async -> Void
    ) {
        self.watching = watching
        self.debounce = debounce
        self.clock = clock
        self.iconPaths = iconPaths
        self.onChange = onChange
    }

    /// The projects with a live stream (for tests).
    var watchedProjects: Set<ProjectID> { Set(watches.keys) }

    /// Starts watching `project`'s root and returns once the stream runs; nothing for a non-git project or one already
    /// watched.
    func watch(_ project: Project) async {
        guard project.isGitRepository, watches[project.id] == nil else { return }
        let id = project.id, onChange = onChange
        let debouncer = Debouncer(delay: debounce, clock: clock) { await onChange(id) }
        let rootURL = URL(fileURLWithPath: project.path, isDirectory: true).canonicalized
        let root = rootURL.path
        let iconPaths = iconPaths
        let handle = watching.watch(
            rootURL, isRelevant: { Self.isConfigFile($0, root: root) || iconPaths.matches(id, eventPath: $0) }, onChange: { debouncer.poke() })
        guard handle.isWatching else {
            handle.stop()
            debouncer.stop()
            Self.logger.error("Couldn't watch \(root, privacy: .public)'s config files: edits apply on the next refresh")
            return
        }
        watches[id] = (handle, debouncer)
        // The stream starts off this actor (#563): a refresh after this returns misses no edit.
        await handle.started()
    }

    /// Stops watching the project; a change waiting out its debounce is dropped.
    func unwatch(_ id: ProjectID) {
        guard let watch = watches.removeValue(forKey: id) else { return }
        watch.debouncer.stop()
        watch.handle.stop()
    }

    func stopAll() {
        for id in Array(watches.keys) { unwatch(id) }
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
        // The files `claude -p` loads unprompted are trust items too (#518): `<root>/.mcp.json`, `<root>/.claude/settings.json`.
        if name == "settings.json", parent.lastPathComponent == ".claude" { return isRoot(parent.deletingLastPathComponent()) }
        guard name == ConfigLoader.repositoryFileName || name == ConfigLoader.localFileName || name == ".mcp.json" else { return false }
        return isRoot(parent)
    }

    /// Runs `fire` once `delay` passes with no `poke`. Synchronous `poke` (from the stream's queue) keeps events ordered.
    private final class Debouncer: Sendable {
        private struct State {
            var generation = 0
            var pending: Task<Void, Never>?
            var stopped = false
        }

        private let state = Mutex(State())
        private let delay: Duration
        private let clock: any Clock<Duration>
        private let fire: @Sendable () async -> Void

        init(delay: Duration, clock: any Clock<Duration>, fire: @escaping @Sendable () async -> Void) {
            self.delay = delay
            self.clock = clock
            self.fire = fire
        }

        func poke() {
            state.withLock { state in
                guard !state.stopped else { return }
                state.pending?.cancel()
                state.generation += 1
                let generation = state.generation
                state.pending = Task { [self] in
                    do { try await clock.sleep(for: delay) } catch { return }
                    guard claim(generation) else { return }
                    await fire()
                }
            }
        }

        /// True when `generation` is still the latest poke and the debouncer runs; it then no longer counts as pending
        /// (a later poke must not cancel the callback it is running).
        private func claim(_ generation: Int) -> Bool {
            state.withLock { state in
                guard !state.stopped, state.generation == generation else { return false }
                state.pending = nil
                return true
            }
        }

        func stop() {
            state.withLock { state in
                state.stopped = true
                state.pending?.cancel()
                state.pending = nil
            }
        }
    }
}
