import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A `FilesServing` the test drives, like `HeldDiffs`: while held, subscribes wait (counted as entered) until
/// `release()`; counts streams handed out and ended; `finishAll()` ends every stream as the service would (archive,
/// shutdown). One-shots answer `notFound`.
actor HeldFiles: FilesServing {
    private var held = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0
    private(set) var ended = 0
    private var feeds: [AsyncStream<FilesChanged>.Continuation] = []
    var failure: ProtocolError?

    func hold() { held = true }

    func release() {
        held = false
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }

    func fail(with error: ProtocolError?) { failure = error }

    /// Wakes the parked `waitFor…` calls so each re-checks (or sees its cancellation): a cancelled test returns instead
    /// of waiting forever (#496). Never opens a hold.
    private func wakeCallWaiters() {
        callWaiters.forEach { $0.resume() }
        callWaiters = []
    }

    func waitForCalls(_ count: Int) async {
        while calls < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { callWaiters.append($0) }
            } onCancel: {
                Task { await self.wakeCallWaiters() }
            }
        }
    }

    func waitForWatches(_ count: Int) async {
        while watches < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { callWaiters.append($0) }
            } onCancel: {
                Task { await self.wakeCallWaiters() }
            }
        }
    }

    func push(_ change: FilesChanged) {
        for feed in feeds { feed.yield(change) }
    }

    func finishAll() {
        for feed in feeds { feed.finish() }
    }

    func subscribe(_ session: SessionID) async throws -> AsyncStream<FilesChanged> {
        calls += 1
        callWaiters.forEach { $0.resume() }
        callWaiters = []
        if held { await withCheckedContinuation { releaseWaiters.append($0) } }
        if let failure { throw failure }
        let (stream, continuation) = AsyncStream.makeStream(of: FilesChanged.self, bufferingPolicy: .bufferingNewest(16))
        continuation.onTermination = { [weak self] _ in Task { await self?.streamEnded() } }
        feeds.append(continuation)
        return stream
    }

    func list(_ session: SessionID, path: String) async throws -> FileListing { throw ProtocolError(code: .notFound, message: path) }
    func read(_ session: SessionID, path: String) async throws -> FileContent { throw ProtocolError(code: .notFound, message: path) }
    func search(_ session: SessionID, query: String) async throws -> FileSearchResult { FileSearchResult(paths: [], truncated: false) }

    /// Answers `path`'s bytes from `offset` (a chunk the test can recognise).
    func readRange(_ session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
        if let failure { throw failure }
        return FileChunk(data: Data(path.utf8.dropFirst(offset).prefix(length)), total: Int64(path.utf8.count), version: "v")
    }

    // MARK: Watches (#474)

    private var watchFeeds: [UUID: (path: String, continuation: AsyncStream<FileChange>.Continuation)] = [:]
    private(set) var watches = 0
    private(set) var watchesEnded = 0

    func watch(_ session: SessionID, path: String) async throws -> AsyncStream<FileChange> {
        watches += 1
        callWaiters.forEach { $0.resume() }
        callWaiters = []
        if held { await withCheckedContinuation { releaseWaiters.append($0) } }
        if let failure { throw failure }
        let (stream, continuation) = AsyncStream.makeStream(of: FileChange.self, bufferingPolicy: .bufferingNewest(4))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in Task { await self?.watchEnded(id) } }
        watchFeeds[id] = (path, continuation)
        return stream
    }

    func change(_ path: String, _ change: FileChange) {
        for feed in watchFeeds.values where feed.path == path { feed.continuation.yield(change) }
    }

    func finishWatches() {
        for feed in watchFeeds.values { feed.continuation.finish() }
    }

    private func watchEnded(_ id: UUID) {
        watchFeeds[id] = nil
        watchesEnded += 1
    }

    private func streamEnded() { ended += 1 }
}
