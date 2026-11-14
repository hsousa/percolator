import CoreServices
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(3))) struct FileWatcherTests {
    @Test func gitInternalsAreIgnoredExceptTheOnesThatMoveTheDiff() {
        #expect(FSEventsWatcher.isRelevant("/w/Sources/A.swift"))
        #expect(FSEventsWatcher.isRelevant("/w/.git/HEAD"))
        #expect(FSEventsWatcher.isRelevant("/w/.git/index"))
        #expect(FSEventsWatcher.isRelevant("/w/.git/refs/heads/main"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git/objects/ab/cdef"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git/index.lock"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git/logs/HEAD"))
        #expect(!FSEventsWatcher.isRelevant("/w/.git"))
    }

    @Test func gitDirsOutsideTheRootCountForHeadIndexAndRefs() {
        let dirs = ["/repo/.git/worktrees/w"]
        #expect(FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/HEAD", gitDirs: dirs))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/index", gitDirs: dirs))
        #expect(!FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/index.lock", gitDirs: dirs))
        #expect(!FSEventsWatcher.isRelevant("/repo/.git/worktrees/w/logs/HEAD", gitDirs: dirs))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/refs/heads/main", gitDirs: ["/repo/.git"]))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/packed-refs", gitDirs: ["/repo/.git"]))
    }

    @Test func aWorktreeIgnoresTheSharedDirectorysHeadAndIndexButKeepsItsRefs() {
        let own = ["/repo/.git/worktrees/w"], shared = ["/repo/.git"]
        func relevant(_ path: String) -> Bool { FSEventsWatcher.isRelevant(path, gitDirs: own, sharedGitDirs: shared) }
        // The worktree's own directory (inside the shared one) is judged first.
        #expect(relevant("/repo/.git/worktrees/w/HEAD"))
        #expect(relevant("/repo/.git/worktrees/w/index"))
        #expect(!relevant("/repo/.git/worktrees/w/index.lock"))
        // The main checkout's and other worktrees' writes are noise.
        #expect(!relevant("/repo/.git/HEAD"))
        #expect(!relevant("/repo/.git/index"))
        #expect(!relevant("/repo/.git/worktrees/other/HEAD"))
        #expect(!relevant("/repo/.git/worktrees/other/index"))
        #expect(!relevant("/repo/.git/objects/ab/cdef"))
        // Branch moves (a base branch, a commit elsewhere) still refresh.
        #expect(relevant("/repo/.git/refs/heads/main"))
        #expect(relevant("/repo/.git/packed-refs"))
        // Paths under the root are unaffected.
        #expect(relevant("/wt/Sources/A.swift"))
        // Without shared directories nothing changes: the git dir keeps HEAD, index and refs.
        #expect(FSEventsWatcher.isRelevant("/repo/.git/HEAD", gitDirs: ["/repo/.git"]))
        #expect(FSEventsWatcher.isRelevant("/repo/.git/index", gitDirs: ["/repo/.git"]))
    }

    @Test(.timeLimit(.minutes(3)))
    func aLinkedWorktreeIgnoresTheSharedDirectorysIndexButHearsItsOwnIndexAndSharedRefs() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        let own = temp.url.appending(path: "own", directoryHint: .isDirectory)
        let common = temp.url.appending(path: "common", directoryHint: .isDirectory)
        for dir in [root, own, common, common.appending(path: "refs/heads", directoryHint: .isDirectory)] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let changes = ChangeCounter()
        let handle = FSEventsWatching(latency: 0.05).watch(root, gitDirs: [own], sharedGitDirs: [common]) { _ in changes.record() }
        defer { handle.stop() }
        // Prime: the stream starts asynchronously, so keep touching the worktree's own HEAD until it fires.
        #expect(try await changes.rewrite(own.appending(path: "HEAD"), untilPast: 0))

        // Negative first: the shared directory's index is another worktree's business.
        #expect(try await changes.staysQuiet { try "x".write(to: common.appending(path: "index"), atomically: true, encoding: .utf8) })

        let baseline = try await changes.settled()
        #expect(try await changes.rewrite(own.appending(path: "index"), untilPast: baseline))
        let settled = try await changes.settled()
        #expect(try await changes.rewrite(common.appending(path: "refs/heads/x"), untilPast: settled))
    }

    @Test(.timeLimit(.minutes(2)))
    func reportsAFileCreatedUnderTheRootAndStopsAfterStop() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let changes = ChangeCounter()
        let handle = FSEventsWatching(latency: 0.05).watch(temp.url, gitDirs: []) { _ in changes.record() }
        #expect(try await changes.rewrite(temp.url.appending(path: "a.txt"), untilPast: 0))

        handle.stop() // waits out a callback already delivering and delivers none after, so the count is final
        let settled = changes.count
        try "y".write(to: temp.url.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(600))
        #expect(changes.count == settled)
    }

    /// `FSEventStreamStart` is a synchronous round trip to fseventsd that took up to 8 s under a loaded full Core run, and
    /// every caller is an actor on the cooperative pool (#563): the stream starts on the watcher's own queue, after the
    /// caller got its handle; the stop's teardown is queued after it.
    @Test func startingTheStreamNeverBlocksTheCaller() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let release = DispatchSemaphore(value: 0)
        let returned = Atomic<Bool>(false), startedAfterReturn = Atomic<Bool>(false), started = Atomic<Bool>(false)
        let watcher = FSEventsWatcher(root: temp.url, latency: 0.05, start: { stream in
            // Bounded: with a start on the caller's thread this times out (no `signal` yet) and records false.
            _ = release.wait(timeout: .now() + 5)
            startedAfterReturn.store(returned.load(ordering: .relaxed), ordering: .relaxed)
            started.store(true, ordering: .relaxed)
            return FSEventStreamStart(stream)
        }, onChange: { _ in })
        returned.store(true, ordering: .relaxed)
        #expect(watcher.isWatching)
        release.signal()
        await watcher.started()
        watcher.stop()
        let ran = started.load(ordering: .relaxed), afterReturn = startedAfterReturn.load(ordering: .relaxed)
        #expect(ran)
        #expect(afterReturn)
        #expect(!watcher.isWatching)
    }

    /// A stop issued while the start is stuck in fseventsd returns at once (callers are actors, test `defer`s and
    /// `deinit`s on the cooperative pool, #617); the stream is still invalidated and released once the start ends, which
    /// frees the callback's context (and `onChange` with it).
    @Test func aStopDuringAStuckStartReturnsAtOnceAndReleasesTheStreamAfterIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let release = DispatchSemaphore(value: 0)
        let startEnded = Atomic<Bool>(false), freed = Atomic<Bool>(false)
        let watcher: FSEventsWatcher = {
            let sentinel = Sentinel { freed.store(true, ordering: .relaxed) }
            return FSEventsWatcher(root: temp.url, latency: 0.05, start: { stream in
                // Bounded: a stop that waits for the start returns after this and fails below, not on the limit.
                _ = release.wait(timeout: .now() + 5)
                startEnded.store(true, ordering: .relaxed)
                return FSEventStreamStart(stream)
            }, onChange: { _ in withExtendedLifetime(sentinel) {} })
        }()
        try #require(watcher.isWatching)
        watcher.stop()
        let waitedForTheStart = startEnded.load(ordering: .relaxed)
        #expect(!waitedForTheStart)
        #expect(!watcher.isWatching)
        let freedEarly = freed.load(ordering: .relaxed)
        #expect(!freedEarly) // the stuck start still uses the stream
        release.signal()
        #expect(await waitFor { freed.load(ordering: .relaxed) })
        watcher.stop() // a second stop is a no-op
    }

    /// The gate between FSEvents callbacks and `onChange`: nothing is delivered once it is closed, and closing waits out
    /// a callback already delivering, so no `onChange` runs after `stop()` returns.
    @Test func aClosedGateDeliversNothingAndClosingWaitsForADeliveryInFlight() async {
        let gate = FileWatchGate()
        let delivered = Atomic<Int>(0)
        gate.deliver { delivered.add(1, ordering: .relaxed) }
        let entered = Atomic<Bool>(false), finished = Atomic<Bool>(false)
        DispatchQueue.global().async {
            gate.deliver {
                entered.store(true, ordering: .relaxed)
                // Never signalled: the delivery ends after 1 s, before which a close that doesn't wait would return.
                _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 1)
                finished.store(true, ordering: .relaxed)
            }
        }
        #expect(await waitFor { entered.load(ordering: .relaxed) })
        gate.close()
        let waited = finished.load(ordering: .relaxed)
        #expect(waited)
        gate.deliver { delivered.add(1, ordering: .relaxed) }
        let count = delivered.load(ordering: .relaxed)
        #expect(count == 1)
        // Closing from inside a delivery (a callback that stops its own watch) doesn't deadlock.
        let reentrant = FileWatchGate()
        reentrant.deliver { reentrant.close() }
        reentrant.close()
    }

    /// The caller has its handle before fseventsd registers the stream (`SinceNow`): `started()` returns only once the
    /// start has run, so a caller reading after it misses no change (#563).
    @Test func startedReturnsOnceTheStreamHasStarted() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let ran = Atomic<Bool>(false)
        let watcher = FSEventsWatcher(root: temp.url, latency: 0.05, start: { stream in
            usleep(200_000) // a slow fseventsd, on the watcher's queue
            ran.store(true, ordering: .relaxed)
            return FSEventStreamStart(stream)
        }, onChange: { _ in })
        await watcher.started()
        let started = ran.load(ordering: .relaxed)
        #expect(started)
        watcher.stop()
        // A stopped (or refused) watch has nothing to wait for.
        await watcher.started()
    }

    /// A start stuck in fseventsd (pegged under a loaded run) doesn't hold a cancelled `started()` (#599: a test's time
    /// limit fired, the test never ended, and the whole run stayed open).
    @Test func aCancelledStartedStopsWaitingOnAStuckStart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let release = DispatchSemaphore(value: 0)
        let startRan = Atomic<Bool>(false)
        let watcher = FSEventsWatcher(root: temp.url, latency: 0.05, start: { stream in
            // Bounded: a `started()` that ignores cancellation returns after this and fails below, not on the limit.
            _ = release.wait(timeout: .now() + 5)
            startRan.store(true, ordering: .relaxed)
            return FSEventStreamStart(stream)
        }, onChange: { _ in })
        // A refused stream has no start to wait for: the cancellation path would go untested.
        try #require(watcher.isWatching)
        let waiting = Task {
            await watcher.started()
            return startRan.load(ordering: .relaxed)
        }
        waiting.cancel()
        let waitedForTheStart = await untilCancelled(waiting)
        #expect(waitedForTheStart == false)
        release.signal()
        watcher.stop()
    }

    @Test func dropsRootChangesAndRelevantMustScansAskForARescan() {
        let plain = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
        let mustScan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
        func events(_ path: String, _ flag: FSEventStreamEventFlags) -> FileEvents? {
            FSEventsWatcher.events([path], flags: [flag], gitDirs: [], sharedGitDirs: [])
        }
        #expect(events("/w/a.txt", plain) == FileEvents(paths: ["/w/a.txt"]))
        #expect(events("/w/.git/objects/ab", plain) == nil)
        #expect(events("/w/src", mustScan) == FileEvents(paths: ["/w/src"], rescan: true))
        // A must-scan on git noise is still noise.
        #expect(events("/w/.git/objects", mustScan) == nil)
        for dropped in [kFSEventStreamEventFlagUserDropped, kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagRootChanged] {
            let flag = FSEventStreamEventFlags(dropped | kFSEventStreamEventFlagMustScanSubDirs)
            #expect(events("/w/.git/objects", flag) == FileEvents(paths: [], rescan: true))
            #expect(events("/w", flag) == FileEvents(paths: ["/w"], rescan: true))
        }
        let mixed = FSEventsWatcher.events(["/w/a", "/w/b"], flags: [plain, mustScan], gitDirs: [], sharedGitDirs: [])
        #expect(mixed == FileEvents(paths: ["/w/a", "/w/b"], rescan: true))
    }

    @Test(.timeLimit(.minutes(2)))
    func reportsTheChangedPathsAndDropsGitNoise() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.canonicalized
        try FileManager.default.createDirectory(at: root.appending(path: ".git/objects"), withIntermediateDirectories: true)
        let paths = Mutex<[String]>([])
        let handle = FSEventsWatching(latency: 0.05).watch(root, gitDirs: []) { batch in paths.withLock { $0 += batch.paths } }
        defer { handle.stop() }
        let target = root.appending(path: "seen.txt").path
        // The stream starts asynchronously: keep writing until the path shows up (never a fixed pause, #188). Up to 60 s like
        // `ChangeCounter.rewrite`: a pegged fseventsd delivered nothing for 10 s (#599).
        var attempts = 0
        let deadline = ContinuousClock.now + .seconds(60)
        while !paths.withLock({ $0.contains(target) }), ContinuousClock.now < deadline {
            try "x\(attempts)".write(toFile: target, atomically: false, encoding: .utf8)
            try "o".write(to: root.appending(path: ".git/objects/ab"), atomically: false, encoding: .utf8)
            try await Task.sleep(for: .milliseconds(50))
            attempts += 1
        }
        #expect(paths.withLock { $0.contains(target) })
        #expect(paths.withLock { !$0.contains { $0.contains("/.git/objects") } })
    }
}

/// Counts a watcher's callbacks and waits on them by condition, never by a fixed pause (#188): the stream starts
/// asynchronously and reports only changes made once it runs (`SinceNow`), and when the machine is busy (the full package
/// lane, whose git fixtures write thousands of files, beside a UI-test VM) FSEvents delivers many seconds late or
/// coalesces a single write away.
private final class ChangeCounter: Sendable {
    private let changes = Atomic<Int>(0)

    var count: Int { changes.load(ordering: .relaxed) }

    func record() { changes.add(1, ordering: .relaxed) }

    /// Rewrites `url` until a change past `previous` is reported, or `limit` passes; true when one was.
    func rewrite(_ url: URL, untilPast previous: Int, limit: Duration = .seconds(60)) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        var attempt = 0
        while count <= previous, ContinuousClock.now < deadline {
            try "w\(attempt)".write(to: url, atomically: true, encoding: .utf8)
            attempt += 1
            try await Task.sleep(for: .milliseconds(200))
        }
        return count > previous
    }

    /// True once `write` brings no change within `window`, each attempt from a freshly settled count. Late events for
    /// earlier writes (the priming loop's, queued behind a slow stream start) can still arrive after `settled()`'s quiet
    /// period and would read as this write's, so it tries up to `attempts` times; a watcher that reports the write fails
    /// every attempt. Accepted cost: a broken filter whose event takes longer than `window` every time would pass, which a
    /// single attempt allowed too.
    func staysQuiet(after write: () throws -> Void, window: Duration = .milliseconds(1500), attempts: Int = 3) async throws -> Bool {
        for _ in 0 ..< attempts {
            let baseline = try await settled()
            try write()
            try await Task.sleep(for: window)
            if count == baseline { return true }
        }
        return false
    }

    /// The count once no change has arrived for `quiet` (late events for earlier writes), waiting at most `limit`.
    func settled(quiet: Duration = .seconds(2), limit: Duration = .seconds(30)) async throws -> Int {
        let deadline = ContinuousClock.now + limit
        var last = count
        repeat {
            try await Task.sleep(for: quiet)
            let now = count
            if now == last { return now }
            last = now
        } while ContinuousClock.now < deadline
        return last
    }
}

/// Runs `onDeinit` when freed: shows that whatever held it (a stream's callback context) let go.
private final class Sentinel: Sendable {
    let onDeinit: @Sendable () -> Void
    init(_ onDeinit: @escaping @Sendable () -> Void) { self.onDeinit = onDeinit }
    deinit { onDeinit() }
}
