import Foundation
import Observation

/// Whether a phone's live video (browser and simulator tabs) runs (#1196): while the app is in front, and for `away`
/// after it leaves, so a quick look at another app finds the page as it was; past that the tabs drop their media leases
/// (the host link itself stays). Back in front, live again at once.
@MainActor @Observable
public final class VideoGrace {
    /// How long video goes on with the app in the background.
    public static let away: Duration = .seconds(30)

    public private(set) var live = true
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var ending: Task<Void, Never>?

    public init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// The app came to the front (`true`) or went to the background (`false`).
    public func setForeground(_ foreground: Bool) {
        ending?.cancel()
        ending = nil
        inBackground = !foreground
        guard !foreground else {
            live = true
            return
        }
        guard live else { return }
        ending = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.away)) != nil, !Task.isCancelled else { return }
            self?.live = false
        }
    }

    /// Ends the grace at once (iOS is about to suspend the app: its timer could not fire). Nothing in the foreground.
    public func endNow() {
        guard inBackground else { return }
        ending?.cancel()
        ending = nil
        live = false
    }
}
