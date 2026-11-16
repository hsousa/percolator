import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// The label of the dispatch queue running the caller (a cooperative-pool thread has none of ours).
func currentQueueLabel() -> String {
    String(cString: __dispatch_queue_get_label(nil))
}

extension StateStore {
    /// Where the store's isolated code runs (#649).
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension HostCacheStore {
    /// Where the cache's isolated code runs (#649).
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension AccountStore {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension AttachmentStore {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension BrowserGrantStore {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension DeviceStore {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension RememberedProjects {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension ScreenshotCache {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension TranscriptTail {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

extension ShellEnvironment {
    func isolatedQueueLabel() -> String { currentQueueLabel() }
}

/// Blocking file work runs on the daemon's I/O queue, never a cooperative-pool thread (#649).
@Suite(.timeLimit(.minutes(1))) struct BlockingIOTests {
    @Test func workRunsOnTheIOQueue() async throws {
        let label = try await BlockingIO.run { currentQueueLabel() }
        #expect(label == BlockingIO.queueLabel)
    }

    @Test func returnsTheValueAndRethrowsTheError() async throws {
        #expect(try await BlockingIO.run { 42 } == 42)
        await #expect(throws: POSIXError.self) {
            try await BlockingIO.run { () throws -> Int in throw POSIXError(.EIO) }
        }
    }

    /// A cancelled caller stops waiting at once; the stuck work keeps its thread until it returns.
    @Test func aCancelledCallerStopsWaitingOnStalledWork() async {
        let gate = DispatchSemaphore(value: 0)
        let freed = Atomic<Bool>(false)
        let free: @Sendable () -> Void = { if !freed.exchange(true, ordering: .relaxed) { gate.signal() } }
        defer { free() }
        let (started, began) = AsyncStream.makeStream(of: Void.self)
        let waiting = Task { try await BlockingIO.run { began.yield(); gate.wait(); return 1 } }
        // Cancel only once the work is running (a caller cancelled earlier never starts it: the next test).
        for await _ in started { break }
        waiting.cancel()
        // Backstop, not logic: frees the work after 5 s so a caller that ignores cancellation fails below, not on the limit.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { free() }
        var thrown: (any Error)?
        do { _ = try await untilCancelled(waiting) } catch { thrown = error }
        let freedFirst = freed.load(ordering: .relaxed)
        #expect(!freedFirst, "the caller waited for the stuck work")
        #expect(thrown is CancellationError)
    }

    @Test func aCallerCancelledBeforehandNeverStartsTheWork() async {
        let ran = Atomic<Bool>(false)
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await BlockingIO.run { ran.store(true, ordering: .relaxed); return 1 }
        }
        await #expect(throws: CancellationError.self) { try await untilCancelled(caller) }
        // The queue starts blocks in order: one queued after the caller's has started once this returns.
        _ = try? await BlockingIO.run { 0 }
        let didRun = ran.load(ordering: .relaxed)
        #expect(!didRun)
    }

    @Test func runToCompletionRunsOnTheIOQueue() async {
        let label = await BlockingIO.runToCompletion { currentQueueLabel() }
        #expect(label == BlockingIO.queueLabel)
    }

    /// Cleanup must happen: a caller cancelled before the work started still runs it and gets its result.
    @Test func runToCompletionRunsForACancelledCaller() async {
        let ran = Atomic<Bool>(false)
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await BlockingIO.runToCompletion { ran.store(true, ordering: .relaxed); return 7 }
        }
        #expect(await untilCancelled(caller) == 7)
        let didRun = ran.load(ordering: .relaxed)
        #expect(didRun)
    }

    /// A caller cancelled while the work runs keeps waiting for it.
    @Test func runToCompletionWaitsOutACancellationMidWork() async {
        let (started, began) = AsyncStream.makeStream(of: Void.self)
        let gate = DispatchSemaphore(value: 0)
        let caller = Task { await BlockingIO.runToCompletion { began.yield(); gate.wait(); return 3 } }
        for await _ in started { break }
        caller.cancel()
        gate.signal()
        #expect(await untilCancelled(caller) == 3)
    }

    @Test func theStateStoreRunsOnItsOwnQueue() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = StateStore(paths: PercolatorPaths(root: temp.url), hub: EventHub())
        #expect(await store.isolatedQueueLabel() == StateStore.queueLabel)
    }

    @Test func theHostCacheRunsOnItsOwnQueue() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let cache = HostCacheStore(url: paths.claudeCacheFile, state: StateStore(paths: paths, hub: EventHub()))
        #expect(await cache.isolatedQueueLabel() == HostCacheStore.queueLabel)
    }

    /// The actors that do synchronous file work on most calls run on queues of their own (#761).
    @Test func theFileBackedActorsRunOnTheirOwnQueues() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let accounts = AccountStore(
            root: temp.url.appending(path: "accounts"), sharedClaudeDirectory: temp.url.appending(path: "claude"),
            sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex")
        )
        #expect(await accounts.isolatedQueueLabel() == AccountStore.queueLabel)
        let attachments = AttachmentStore(paths: paths, host: ManagerFixture.host)
        #expect(await attachments.isolatedQueueLabel() == AttachmentStore.queueLabel)
        let grants = BrowserGrantStore(url: temp.url.appending(path: "grants.json"))
        #expect(await grants.isolatedQueueLabel() == BrowserGrantStore.queueLabel)
        let devices = DeviceStore(file: temp.url.appending(path: "devices.json"))
        #expect(await devices.isolatedQueueLabel() == DeviceStore.queueLabel)
        let remembered = RememberedProjects(url: temp.url.appending(path: "remembered.json"))
        #expect(await remembered.isolatedQueueLabel() == RememberedProjects.queueLabel)
        let screenshots = ScreenshotCache(root: temp.url.appending(path: "shots"))
        #expect(await screenshots.isolatedQueueLabel() == ScreenshotCache.queueLabel)
        let tail = TranscriptTail(locate: { nil }, publish: { _ in })
        #expect(await tail.isolatedQueueLabel() == TranscriptTail.queueLabel)
        let shell = ShellEnvironment(startupFiles: [])
        #expect(await shell.isolatedQueueLabel() == ShellEnvironment.queueLabel)
    }
}
