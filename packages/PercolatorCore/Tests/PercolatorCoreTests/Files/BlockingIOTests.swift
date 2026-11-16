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
}
