import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionWatchesTests {
    static let a = SessionID(host: HostID(rawValue: "h"), local: "a")
    static let b = SessionID(host: HostID(rawValue: "h"), local: "b")
    static let root = URL(fileURLWithPath: "/tmp/w")

    @Test func oneStreamPerSessionSharedByEveryListenerAndStoppedWithTheLast() {
        let watching = FakeWatching()
        let watches = SessionWatches(watching: watching)
        let first = Mutex<[[String]]>([])
        let second = Mutex<[[String]]>([])
        let one = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in first.withLock { $0.append(events.paths) } }
        let two = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in second.withLock { $0.append(events.paths) } }
        #expect(watching.started == 1)
        #expect(watches.count == 1)

        watching.fire(["/tmp/w/x"])
        #expect(first.withLock { $0 } == [["/tmp/w/x"]])
        #expect(second.withLock { $0 } == [["/tmp/w/x"]])

        watches.release(Self.a, token: one)
        #expect(watching.stopped == 0)
        watching.fire(["/tmp/w/y"])
        #expect(first.withLock { $0.count } == 1)
        #expect(second.withLock { $0.count } == 2)
        watches.release(Self.a, token: two)
        #expect(watching.stopped == 1)
        #expect(watches.count == 0)
    }

    @Test func sessionsGetTheirOwnStreamAndAReacquireStartsANewOne() {
        let watching = FakeWatching()
        let watches = SessionWatches(watching: watching)
        let tokenA = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        _ = watches.acquire(Self.b, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.started == 2)
        watches.release(Self.a, token: tokenA)
        _ = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.started == 3)
        #expect(watching.stopped == 1)
    }

    @Test func releasingAnUnknownTokenChangesNothing() {
        let watching = FakeWatching()
        let watches = SessionWatches(watching: watching)
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        watches.release(Self.a, token: UUID())
        watches.release(Self.b, token: UUID())
        #expect(watching.stopped == 0)
        #expect(watches.count == 1)
        // Releasing the same token twice stops once.
        watches.release(Self.a, token: token)
        watches.release(Self.a, token: token)
        #expect(watching.stopped == 1)
    }

    @Test func theFirstAcquirersGitDirsStartTheStream() {
        let watching = FakeWatching()
        let watches = SessionWatches(watching: watching)
        let own = URL(fileURLWithPath: "/tmp/g/own")
        let common = URL(fileURLWithPath: "/tmp/g")
        _ = watches.acquire(Self.a, root: Self.root, gitDirs: [own], sharedGitDirs: [common]) { _ in }
        _ = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.gitDirs == [[own]])
        #expect(watching.sharedGitDirs == [[common]])
    }

    /// FSEvents refusing the folder: the listeners stay registered (and are polled, see below), the session counts as
    /// watched until the last release; a later acquire after that retries FSEvents.
    @Test func aRefusedStreamIsKeptUntilTheLastReleaseAndThenRetried() {
        let watching = RefusingWatching()
        let watches = SessionWatches(watching: watching)
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        let second = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.started.withLock { $0 } == 1)
        #expect(watches.count == 1)
        watches.release(Self.a, token: token)
        #expect(watches.count == 1)
        watches.release(Self.a, token: second)
        #expect(watches.count == 0)
        _ = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.started.withLock { $0 } == 2)
    }
}

extension SessionWatchesTests {
    /// The token is released while its stream is still starting: the stream is stopped, nothing stays live.
    @Test func aStreamWhoseEntryWasReleasedWhileStartingIsStopped() {
        let watching = ScriptedWatching()
        let watches = SessionWatches(watching: watching)
        let token = UUID()
        watching.onFirstWatch { watches.release(Self.a, token: token) }
        _ = watches.acquire(Self.a, token: token, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.started == 1)
        #expect(watching.stopped == [0])
        #expect(watches.count == 0)
    }

    /// Released, then acquired again (a newer generation) while the first stream was starting: the newer stream is the
    /// session's only live one, the stale one is stopped, and its late events reach nobody.
    @Test func aStaleStreamNeverReplacesOrFeedsANewerGeneration() {
        let watching = ScriptedWatching()
        let watches = SessionWatches(watching: watching)
        let stale = Mutex<[[String]]>([])
        let fresh = Mutex<[[String]]>([])
        let token = UUID()
        watching.onFirstWatch {
            watches.release(Self.a, token: token)
            _ = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in fresh.withLock { $0.append(events.paths) } }
        }
        _ = watches.acquire(Self.a, token: token, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in
            stale.withLock { $0.append(events.paths) }
        }
        #expect(watching.started == 2)
        #expect(watching.stopped == [0])
        #expect(watches.count == 1)

        watching.fire(stream: 0, ["/tmp/w/late"])
        watching.fire(stream: 1, ["/tmp/w/new"])
        #expect(stale.withLock { $0 }.isEmpty)
        #expect(fresh.withLock { $0 } == [["/tmp/w/new"]])
    }
}

/// A refused stream is polled (#253): every `pollInterval` each listener hears a `rescan` batch until the last release.
/// `activePolls` counts poll tasks until their loop exits, so "nothing left running" is checked without wall-clock waits.
extension SessionWatchesTests {
    static let poll = Duration.milliseconds(20)
    static let rescan = FileEvents(paths: [], rescan: true)

    @Test(.timeLimit(.minutes(1)))
    func aRefusedStreamIsPolledWithRescansForEveryListener() async {
        let watches = SessionWatches(watching: RefusingWatching(), pollInterval: Self.poll)
        let first = Mutex<[FileEvents]>([])
        let second = Mutex<[FileEvents]>([])
        let one = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in first.withLock { $0.append(events) } }
        let two = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in second.withLock { $0.append(events) } }
        defer {
            watches.release(Self.a, token: one)
            watches.release(Self.a, token: two)
        }
        #expect(watches.activePolls == 1)
        #expect(await pollUntil { first.withLock { $0.count } >= 3 && second.withLock { $0.count } >= 3 })
        #expect(first.withLock { $0 }.allSatisfy { $0 == Self.rescan })
        #expect(second.withLock { $0 }.allSatisfy { $0 == Self.rescan })
    }

    /// Only the last release ends the polling: the listener still registered keeps hearing it until then.
    @Test(.timeLimit(.minutes(1)))
    func pollingStopsAtTheLastRelease() async {
        let watches = SessionWatches(watching: RefusingWatching(), pollInterval: Self.poll)
        let heard = Mutex(0)
        let one = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        let two = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in heard.withLock { $0 += 1 } }
        watches.release(Self.a, token: one)
        let afterFirst = heard.withLock { $0 }
        #expect(await pollUntil { heard.withLock { $0 } >= afterFirst + 2 })
        #expect(watches.activePolls == 1)
        watches.release(Self.a, token: two)
        #expect(await pollUntil { watches.activePolls == 0 })
        #expect(watches.count == 0)
    }

    /// The last release cancels a poll still sleeping: it ends at once (the interval is an hour, so ending on its own at
    /// the next tick can't pass), having delivered nothing.
    @Test(.timeLimit(.minutes(1)))
    func theLastReleaseCancelsAPendingPollAtOnce() async {
        let watches = SessionWatches(watching: RefusingWatching(), pollInterval: .seconds(3600))
        let heard = Mutex(0)
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in heard.withLock { $0 += 1 } }
        #expect(watches.activePolls == 1)
        watches.release(Self.a, token: token)
        #expect(await pollUntil { watches.activePolls == 0 })
        #expect(heard.withLock { $0 } == 0)
        #expect(watches.count == 0)
    }

    /// A reacquire after the last release polls for the new generation only: the old poll is gone, the old listener
    /// hears nothing more, one poll runs.
    @Test(.timeLimit(.minutes(1)))
    func aReacquiredRefusedStreamPollsOnlyItsNewListeners() async {
        let watching = RefusingWatching()
        let watches = SessionWatches(watching: watching, pollInterval: Self.poll)
        let old = Mutex(0)
        let fresh = Mutex(0)
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in old.withLock { $0 += 1 } }
        #expect(await pollUntil { old.withLock { $0 } >= 1 })
        watches.release(Self.a, token: token)
        #expect(await pollUntil { watches.activePolls == 0 })
        let oldHeard = old.withLock { $0 }
        let next = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in fresh.withLock { $0 += 1 } }
        defer { watches.release(Self.a, token: next) }
        #expect(watching.started.withLock { $0 } == 2)
        #expect(watches.activePolls == 1)
        #expect(await pollUntil { fresh.withLock { $0 } >= 3 })
        #expect(old.withLock { $0 } == oldHeard)
        #expect(watches.activePolls == 1)
    }

    @Test func aLiveStreamIsNeverPolled() {
        let watching = FakeWatching()
        let watches = SessionWatches(watching: watching, pollInterval: Self.poll)
        let heard = Mutex<[FileEvents]>([])
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { events in heard.withLock { $0.append(events) } }
        defer { watches.release(Self.a, token: token) }
        #expect(watches.activePolls == 0)
        watching.fire(["/tmp/w/x"])
        #expect(heard.withLock { $0 } == [FileEvents(paths: ["/tmp/w/x"])])
    }

    /// A refused stream whose entry was released while it was starting is stopped and polls nothing.
    @Test func aRefusedStreamReleasedWhileStartingStartsNoPoll() {
        let watching = ScriptedWatching(refusing: true)
        let watches = SessionWatches(watching: watching, pollInterval: Self.poll)
        let token = UUID()
        watching.onFirstWatch { watches.release(Self.a, token: token) }
        _ = watches.acquire(Self.a, token: token, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        #expect(watching.stopped == [0])
        #expect(watches.activePolls == 0)
        #expect(watches.count == 0)
    }

    /// A refused stream still starting when its entry was released and replaced is never installed, so it starts no poll;
    /// the newer (also refused) generation's single poll reaches only its own listener and ends at its last release.
    @Test(.timeLimit(.minutes(1)))
    func aStaleRefusedStreamStartsNoPoll() async throws {
        let watching = ScriptedWatching(refusing: true)
        let watches = SessionWatches(watching: watching, pollInterval: Self.poll)
        let stale = Mutex(0)
        let fresh = Mutex(0)
        let token = UUID()
        let newer = Mutex<UUID?>(nil)
        watching.onFirstWatch {
            watches.release(Self.a, token: token)
            let next = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in fresh.withLock { $0 += 1 } }
            newer.withLock { $0 = next }
        }
        _ = watches.acquire(Self.a, token: token, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in stale.withLock { $0 += 1 } }
        #expect(watching.started == 2)
        #expect(watching.stopped == [0])
        #expect(watches.activePolls == 1)
        #expect(await pollUntil { fresh.withLock { $0 } >= 3 })
        #expect(stale.withLock { $0 } == 0)
        let next = try #require(newer.withLock { $0 })
        watches.release(Self.a, token: next)
        #expect(await pollUntil { watches.activePolls == 0 })
    }

    /// `ready` returns only once the session's stream runs (its start is off the caller's thread, #563), and at once for a
    /// session with no entry.
    @Test(.timeLimit(.minutes(1)))
    func readyWaitsUntilTheStreamRuns() async {
        let watching = GatedStartWatching()
        defer { watching.open() }
        let watches = SessionWatches(watching: watching)
        await watches.ready(Self.a)
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        defer { watches.release(Self.a, token: token) }
        let ready = Atomic<Bool>(false)
        let waiting = Task {
            await watches.ready(Self.a)
            ready.store(true, ordering: .relaxed)
        }
        defer { waiting.cancel() }
        #expect(await pollUntil { watching.waiters == 1 })
        let early = ready.load(ordering: .relaxed)
        #expect(!early)
        watching.open()
        #expect(await pollUntil { ready.load(ordering: .relaxed) })
    }

    /// A `ready` arriving while the first `acquire` is still creating the stream (entry made, handle not yet installed)
    /// waits for the install instead of returning early.
    @Test(.timeLimit(.minutes(1)))
    func readyDuringTheFirstAcquireWaitsForItsHandle() async {
        let watching = ScriptedWatching()
        let watches = SessionWatches(watching: watching)
        let ready = Atomic<Bool>(false)
        let waiting = Mutex<Task<Void, Never>?>(nil)
        watching.onFirstWatch {
            waiting.withLock {
                $0 = Task {
                    await watches.ready(Self.a)
                    ready.store(true, ordering: .relaxed)
                }
            }
            // Bounded: give `ready` time to find the entry without a handle and keep yielding.
            usleep(300_000)
        }
        let token = watches.acquire(Self.a, root: Self.root, gitDirs: [], sharedGitDirs: []) { _ in }
        defer { watches.release(Self.a, token: token) }
        defer { waiting.withLock { $0?.cancel() } }
        #expect(await pollUntil { ready.load(ordering: .relaxed) })
    }
}

/// A `FileWatching` whose handles' `started()` waits until `open()` (a slow fseventsd).
private final class GatedStartWatching: FileWatching, Sendable {
    private struct State {
        var opened = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// `started()` calls still waiting.
    var waiters: Int { state.withLock { $0.waiting.count } }

    func open() {
        let waiting = state.withLock { state in
            state.opened = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        Handle(owner: self)
    }

    private struct Handle: FileWatchHandle {
        let owner: GatedStartWatching
        func stop() {}
        func started() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resume = owner.state.withLock { state in
                    if !state.opened { state.waiting.append(continuation) }
                    return state.opened
                }
                if resume { continuation.resume() }
            }
        }
    }
}

/// A `FileWatching` that runs a hook inside its first `watch` (before it returns) and keeps every stream's callback,
/// stopped or not, so a test can fire a stale stream. `refusing`: every handle reports `isWatching == false`.
private final class ScriptedWatching: FileWatching, Sendable {
    private let refusing: Bool

    init(refusing: Bool = false) {
        self.refusing = refusing
    }

    private struct State {
        var hook: (@Sendable () -> Void)?
        var callbacks: [@Sendable (FileEvents) -> Void] = []
        var stopped: [Int] = []
    }

    private let state = Mutex(State())

    var started: Int { state.withLock { $0.callbacks.count } }
    var stopped: [Int] { state.withLock { $0.stopped } }

    func onFirstWatch(_ hook: @escaping @Sendable () -> Void) { state.withLock { $0.hook = hook } }

    func fire(stream index: Int, _ paths: [String]) {
        let callback = state.withLock { $0.callbacks[index] }
        callback(FileEvents(paths: paths))
    }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        let (index, hook) = state.withLock { state -> (Int, (@Sendable () -> Void)?) in
            state.callbacks.append(onChange)
            defer { state.hook = nil }
            return (state.callbacks.count - 1, state.hook)
        }
        hook?()
        return Handle(owner: self, index: index, isWatching: !refusing)
    }

    private struct Handle: FileWatchHandle {
        let owner: ScriptedWatching
        let index: Int
        let isWatching: Bool
        func stop() { owner.state.withLock { $0.stopped.append(index) } }
    }
}
