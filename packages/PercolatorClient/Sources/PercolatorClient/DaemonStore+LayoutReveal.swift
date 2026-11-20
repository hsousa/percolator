import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `layout.revealed` (#67): the daemon asks every window showing the session to select a tab. One-shot, never part of
    /// the mirror (`EventFanOut`, newest 16 buffered): nothing is replayed. Any number of consumers. Apply with
    /// `ClientSceneState.reveal`.
    public func layoutReveals() -> AsyncStream<LayoutRevealParams> { layoutRevealFanOut.stream() }

    /// Test seam: live `layoutReveals()` streams.
    var layoutRevealStreamCount: Int { layoutRevealFanOut.count }
}
