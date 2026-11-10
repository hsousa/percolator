import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `layout.revealed` (#67): the daemon asks every window showing the session to select a tab. One-shot, never part of
    /// the mirror: a stream sees only reveals that arrive while it is iterated (newest 16 buffered), nothing is replayed.
    /// Any number of consumers; a stream is dropped when its consumer stops iterating. Apply with `ClientSceneState.reveal`.
    public func layoutReveals() -> AsyncStream<LayoutRevealParams> {
        let (stream, continuation) = AsyncStream.makeStream(of: LayoutRevealParams.self, bufferingPolicy: .bufferingNewest(16))
        let id = UUID()
        layoutRevealStreams[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.layoutRevealStreams[id] = nil }
        }
        return stream
    }

    /// Test seam: live `layoutReveals()` streams.
    var layoutRevealStreamCount: Int { layoutRevealStreams.count }

    func deliverLayoutReveal(_ reveal: LayoutRevealParams) {
        for continuation in layoutRevealStreams.values { continuation.yield(reveal) }
    }
}
