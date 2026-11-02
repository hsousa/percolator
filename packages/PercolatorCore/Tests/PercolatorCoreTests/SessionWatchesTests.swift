import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct SessionWatchesTests {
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

    /// FSEvents refusing the folder: the listeners stay registered (nothing arrives), the session counts as watched until
    /// the last release; nothing is pushed (as DiffService before #226). A later acquire after that retries.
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

/// A `FileWatching` that runs a hook inside its first `watch` (before it returns) and keeps every stream's callback,
/// stopped or not, so a test can fire a stale stream.
private final class ScriptedWatching: FileWatching, Sendable {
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
        return Handle(owner: self, index: index)
    }

    private struct Handle: FileWatchHandle {
        let owner: ScriptedWatching
        let index: Int
        func stop() { owner.state.withLock { $0.stopped.append(index) } }
    }
}

/// A `FileWatching` whose every watch FSEvents refused (`isWatching == false`).
private final class RefusingWatching: FileWatching, Sendable {
    let started = Mutex(0)

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        started.withLock { $0 += 1 }
        return Refused()
    }

    private struct Refused: FileWatchHandle {
        func stop() {}
        var isWatching: Bool { false }
    }
}
