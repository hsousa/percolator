import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A `DiffSubscribing` the test drives, standing in for a slow first `git diff`: while held, subscribes wait (counted as
/// entered) until `release()`, ignoring cancellation like `ProcessRunner` does. Counts the streams handed out and ended.
actor HeldDiffs: DiffSubscribing {
    private var held = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0
    private(set) var ended = 0
    /// Each subscribe's scope, in order (#1154).
    private(set) var scopes: [DiffScope] = []
    private var feeds: [AsyncStream<DiffSummary>.Continuation] = []

    func hold() { held = true }

    func release() {
        held = false
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters = []
    }

    /// Wakes the parked `waitFor…` calls so each re-checks (or sees its cancellation): a cancelled test returns instead
    /// of waiting forever (#496). Never opens a hold.
    private func wakeCallWaiters() {
        callWaiters.forEach { $0.resume() }
        callWaiters = []
    }

    /// Returns once `count` subscribes have started (or the caller is cancelled).
    func waitForCalls(_ count: Int) async {
        while calls < count, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { callWaiters.append($0) }
            } onCancel: {
                Task { await self.wakeCallWaiters() }
            }
        }
    }

    /// Pushes `summary` to every live stream.
    func push(_ summary: DiffSummary) {
        for feed in feeds { feed.yield(summary) }
    }

    static func summary(_ session: SessionID, revision: UInt64 = 1) -> DiffSummary {
        DiffSummary(sessionID: session, revision: revision, base: "HEAD", files: [], truncated: false)
    }

    func subscribe(_ session: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        calls += 1
        scopes.append(scope)
        callWaiters.forEach { $0.resume() }
        callWaiters = []
        if held { await withCheckedContinuation { releaseWaiters.append($0) } }
        let (stream, continuation) = AsyncStream.makeStream(of: DiffSummary.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.streamEnded() } }
        feeds.append(continuation)
        return (Self.summary(session), stream)
    }

    func file(_ session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
        throw ProtocolError(code: .notFound, message: "No changes in \(path)")
    }

    func blob(_ session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
        throw ProtocolError(code: .notFound, message: "No changes in \(path)")
    }

    func commit(_ session: SessionID, sha: String) async throws -> DiffSummary {
        throw ProtocolError(code: .notFound, message: "No commit \(sha)")
    }

    private func streamEnded() { ended += 1 }
}
