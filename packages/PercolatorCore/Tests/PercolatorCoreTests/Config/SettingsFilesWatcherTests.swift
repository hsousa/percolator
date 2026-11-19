import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// The CLI settings files host settings read (#668): watched per folder, filtered to the files, debounced; a change
/// re-resolves and publishes the new CLI defaults.
@Suite(.timeLimit(.minutes(1))) struct SettingsFilesWatcherTests {
    final class Calls: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    @Test func aChangeToAWatchedFileFiresOncePerQuietWindow() async {
        let watching = FakeWatching(), clock = ManualClock(), calls = Calls()
        let watcher = SettingsFilesWatcher(watching: watching, debounce: .milliseconds(200), clock: clock) { calls.add() }
        await watcher.watch([URL(fileURLWithPath: "/u/.claude/settings.json")])
        #expect(await watcher.watchedFolders == ["/u/.claude"])
        #expect(watching.fire(path: "/u/.claude/projects/x/1.jsonl") == 0)
        #expect(watching.fire(path: "/u/.claude/settings.json.tmp") == 0)
        #expect(watching.fire(path: "/u/.claude/settings.json") == 1)
        #expect(watching.fire(path: "/u/.claude/settings.json") == 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(200))
        #expect(await waitFor { calls.value == 1 })
        #expect(clock.sleeperCount == 0)
    }

    @Test func theSetIsReplacedAndAnUnchangedSetRestartsNothing() async {
        let watching = FakeWatching(), clock = ManualClock()
        let watcher = SettingsFilesWatcher(watching: watching, clock: clock) {}
        await watcher.watch([URL(fileURLWithPath: "/u/.claude/settings.json")])
        await watcher.watch([URL(fileURLWithPath: "/u/.claude/settings.json")])
        #expect(watching.started == 1)
        await watcher.watch([URL(fileURLWithPath: "/cfg/settings.json")])
        #expect(await watcher.watchedFolders == ["/cfg"])
        #expect(watching.stopped == 1)
        #expect(watching.fire(path: "/u/.claude/settings.json") == 0)
        await watcher.watch([])
        #expect(await watcher.watchedFolders.isEmpty)
        #expect(watching.stopped == 2)
    }

    @Test func aRefusedFolderIsSkipped() async {
        let watcher = SettingsFilesWatcher(watching: RefusingWatching(), clock: ManualClock()) {}
        await watcher.watch([URL(fileURLWithPath: "/missing/settings.json")])
        #expect(await watcher.watchedFolders.isEmpty)
    }

    /// Refuses the first watch (the folder didn't exist yet), then watches through `FakeWatching`.
    final class RefusingOnce: FileWatching, Sendable {
        let fake = FakeWatching()
        private let refused = Mutex(false)

        func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
            fake.watch(root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs, onChange: onChange)
        }

        func watch(_ root: URL, isRelevant: @escaping @Sendable (String) -> Bool, onChange: @escaping @Sendable () -> Void) -> any FileWatchHandle {
            let first = refused.withLock { done in defer { done = true }; return !done }
            return first ? RefusingWatching().watch(root, gitDirs: [], sharedGitDirs: [], onChange: { _ in })
                : fake.watch(root, isRelevant: isRelevant, onChange: onChange)
        }
    }

    /// A folder refused once (Claude not installed yet) is tried again on the next resolve with the same files; a
    /// watched folder isn't restarted.
    @Test func aRefusedFolderIsRetriedAndAWatchedOneKept() async {
        let watching = RefusingOnce()
        let watcher = SettingsFilesWatcher(watching: watching, clock: ManualClock()) {}
        let files = [URL(fileURLWithPath: "/u/.claude/settings.json"), URL(fileURLWithPath: "/cfg/settings.json")]
        await watcher.watch(files)
        #expect(await watcher.watchedFolders.count == 1)
        await watcher.watch(files)
        #expect(await watcher.watchedFolders == ["/u/.claude", "/cfg"])
        #expect(watching.fake.started == 2)
        await watcher.watch(files)
        #expect(watching.fake.started == 2)
        #expect(watching.fake.stopped == 0)
    }

    @Test func stopEndsEveryStream() async {
        let watching = FakeWatching()
        let watcher = SettingsFilesWatcher(watching: watching, clock: ManualClock()) {}
        await watcher.watch([URL(fileURLWithPath: "/a/settings.json"), URL(fileURLWithPath: "/b/settings.json")])
        await watcher.stop()
        #expect(watching.stopped == 2)
        #expect(await watcher.watchedFolders.isEmpty)
    }

    /// Wired into the service: the first resolve starts the watch; an edit runs the service's file action (the daemon's:
    /// probe the CLI again).
    @Test func anEditedCLISettingsFileRunsTheFilesChangedAction() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let file = temp.url.appending(path: "settings.json")
        let watching = FakeWatching(), clock = ManualClock(), calls = Calls()
        let service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            probes: HostSettingsService.Probes(appleModelAvailable: { nil }, userShimsInstalled: { nil }, cliDefaultsFiles: { [file] }),
            watching: watching, watchClock: clock, publish: { _ in })
        await service.onCLIFilesChanged { calls.add() }
        await service.refresh()
        #expect(watching.fire(path: file.canonicalized.path) == 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(200))
        #expect(await waitFor { calls.value == 1 })
        await service.stop()
        #expect(watching.stopped == 1)
    }
}
