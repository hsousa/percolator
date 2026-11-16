import Foundation
import Synchronization
import PercolatorProtocol

/// `DiffService`'s newest summary per watched session (#728), read by `GitStatusService` so a session with a Diff tab
/// open has its diff computed once: +/− come from here, and only `status` + `rev-list` run for `Session.git`. Set when
/// a watch starts or publishes, removed when it ends; each change is announced by session id.
final class DiffSummaries: Sendable {
    private struct Entry {
        let summary: DiffSummary
        /// The base ref the watch diffs against (resolved at subscribe; a later config change leaves it).
        let baseRef: String
    }

    private struct State {
        var summaries: [SessionID: Entry] = [:]
        var followers: [UUID: AsyncStream<SessionID>.Continuation] = [:]
    }

    private let state = Mutex(State())

    init() {}

    func summary(_ id: SessionID) -> DiffSummary? {
        state.withLock { $0.summaries[id]?.summary }
    }

    /// The watch's files when it diffs against `baseRef` (nil otherwise: +/− against another base would mix two bases
    /// with ahead/behind).
    func files(_ id: SessionID, baseRef: String) -> [DiffFileSummary]? {
        state.withLock { state in
            guard let entry = state.summaries[id], entry.baseRef == baseRef else { return nil }
            return entry.summary.files
        }
    }

    func publish(_ summary: DiffSummary, baseRef: String) {
        state.withLock { state in
            state.summaries[summary.sessionID] = Entry(summary: summary, baseRef: baseRef)
            for follower in state.followers.values { follower.yield(summary.sessionID) }
        }
    }

    func remove(_ id: SessionID) {
        state.withLock { state in
            guard state.summaries.removeValue(forKey: id) != nil else { return }
            for follower in state.followers.values { follower.yield(id) }
        }
    }

    /// The id of each session whose summary was set or removed, in order; read `summary(_:)` for the newest.
    func changes() -> AsyncStream<SessionID> {
        let (stream, continuation) = AsyncStream.makeStream(of: SessionID.self)
        let id = UUID()
        state.withLock { $0.followers[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.followers.removeValue(forKey: id) } }
        return stream
    }
}
