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

    func fail(with error: ProtocolError) { failure = error }

    func waitForCalls(_ count: Int) async {
        while calls < count { await withCheckedContinuation { callWaiters.append($0) } }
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

    private func streamEnded() { ended += 1 }
}
