import Foundation
import Synchronization
import PercolatorProtocol

/// The sessions clients show (`session.visible`, #728): one set per connection, replaced by each request and dropped
/// when the connection ends. `GitStatusService` refreshes the union's summaries first. No report = nothing shown.
final class SessionVisibility: Sendable {
    /// Ids past this many in one request are ignored (a client shows a handful; a remote peer can't grow the set).
    static let maxPerConnection = 64

    private struct State {
        var sets: [UUID: Set<SessionID>] = [:]
        var union: Set<SessionID> = []
        var followers: [UUID: AsyncStream<Set<SessionID>>.Continuation] = [:]
    }

    private let state = Mutex(State())
    private let maxPerConnection: Int

    init(maxPerConnection: Int = SessionVisibility.maxPerConnection) {
        self.maxPerConnection = max(0, maxPerConnection)
    }

    var union: Set<SessionID> { state.withLock { $0.union } }

    func set(_ ids: [SessionID], for connection: UUID) {
        let kept = Set(ids.prefix(maxPerConnection))
        update { $0.sets[connection] = kept.isEmpty ? nil : kept }
    }

    func drop(_ connection: UUID) {
        update { $0.sets[connection] = nil }
    }

    /// The union now, then each change (newest only). Yielded under the lock, so a follower sees changes in order.
    func updates() -> AsyncStream<Set<SessionID>> {
        let (stream, continuation) = AsyncStream.makeStream(of: Set<SessionID>.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { state in
            state.followers[id] = continuation
            continuation.yield(state.union)
        }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.followers.removeValue(forKey: id) } }
        return stream
    }

    private func update(_ change: (inout State) -> Void) {
        state.withLock { state in
            change(&state)
            let union = state.sets.values.reduce(into: Set<SessionID>()) { $0.formUnion($1) }
            guard union != state.union else { return }
            state.union = union
            for follower in state.followers.values { follower.yield(union) }
        }
    }
}
