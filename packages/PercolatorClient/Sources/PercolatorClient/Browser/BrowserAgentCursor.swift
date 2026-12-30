import Observation
import PercolatorProtocol

/// The cursor drawn where an agent acts on a page (#1682), one per view of the page. It appears at its first place (never flying
/// in from where it faded), glides from there on, ripples on each click and fades `linger` after the last action.
@MainActor @Observable public final class BrowserAgentCursor {
    public struct Ripple: Equatable, Sendable {
        /// Never repeats, so a second click on the same spot ripples again.
        public let id: Int
        public let pointer: BrowserAgentPointer
    }

    public static let linger: Duration = .milliseconds(1500)

    /// Where it is, or was when it faded; nil: nothing acted yet.
    public private(set) var pointer: BrowserAgentPointer?
    public private(set) var isShown = false
    /// The latest click's, until the cursor fades: a view drawn anew later never plays it again.
    public private(set) var ripple: Ripple?
    @ObservationIgnored private var ripples = 0
    @ObservationIgnored private var travel: Task<Void, Never>?
    @ObservationIgnored private var fade: Task<Void, Never>?
    /// A click that came while the cursor was on its way (the app was busy, or the move was missed): it ripples on arrival.
    @ObservationIgnored private var waitingClick: BrowserAgentPointer?
    private let clock: any Clock<Duration>

    public init(clock: any Clock<Duration> = ContinuousClock()) { self.clock = clock }

    /// It glides to `next`: shown, and somewhere else.
    public func glides(to next: BrowserAgentPointer) -> Bool {
        guard isShown, let pointer else { return false }
        return !pointer.isNear(next)
    }

    /// `animated` false (Reduce Motion): it is there at once.
    public func show(_ next: BrowserAgentPointer, animated: Bool) {
        waitingClick = nil
        if animated, glides(to: next) {
            travel?.cancel()
            travel = after(BrowserAgentPointer.glide) { $0.arrived() }
        } else if !isShown || !animated {
            endTravel()
        }
        pointer = next
        isShown = true
        if next.kind == .click {
            if travel == nil { startRipple(next) } else { waitingClick = next }
        }
        fade?.cancel()
        fade = after(Self.linger) { $0.hide() }
    }

    /// At once: the person took the page, or the agent is done with it.
    public func hide() {
        fade?.cancel()
        fade = nil
        endTravel()
        waitingClick = nil
        ripple = nil
        isShown = false
    }

    private func arrived() {
        travel = nil
        guard let click = waitingClick else { return }
        waitingClick = nil
        startRipple(click)
    }

    private func endTravel() {
        travel?.cancel()
        travel = nil
    }

    private func startRipple(_ pointer: BrowserAgentPointer) {
        ripples += 1
        ripple = Ripple(id: ripples, pointer: pointer)
    }

    private func after(_ delay: Duration, _ act: @escaping @MainActor (BrowserAgentCursor) -> Void) -> Task<Void, Never> {
        Task { [weak self, clock] in
            guard (try? await clock.sleep(for: delay)) != nil, !Task.isCancelled, let self else { return }
            act(self)
        }
    }
}
