import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `layout.revealed` (#67): the daemon asks every window showing the session to select a tab. One-shot, never part of
    /// the mirror (`EventFanOut`, newest 16 buffered): nothing is replayed. Any number of consumers. Apply with
    /// `ClientSceneState.reveal`.
    public func layoutReveals() -> AsyncStream<LayoutRevealParams> { layoutRevealFanOut.stream() }

    /// Whether `surface` is a tab of the session, or becomes one within `limit`: a request's answer can come before the event that
    /// adds the tab it opened. False when it closed meanwhile (a terminal whose command is over).
    public func tabArrives(
        _ surface: Surface, in id: SessionID, within limit: Duration = .seconds(5), clock: any Clock<Duration> = ContinuousClock()
    ) async -> Bool {
        let isOpen: @MainActor () -> Bool = { [weak self] in self?.session(id)?.effectiveLayout.region(of: surface) != nil }
        if isOpen() { return true }
        let arrival = Task { @MainActor in
            for await open in Observations({ @MainActor in isOpen() }) where open { return true }
            return false
        }
        let timeout = Task {
            do { try await clock.sleep(for: limit) } catch { return }
            arrival.cancel()
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler { await arrival.value } onCancel: { arrival.cancel() }
    }

    /// Test seam: live `layoutReveals()` streams.
    var layoutRevealStreamCount: Int { layoutRevealFanOut.count }
}
