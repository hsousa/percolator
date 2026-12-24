import PercolatorProtocol

/// A simulator a clicked notification asked This Mac's build queue to show (#1573). It waits for a live queue whose booted
/// simulators are known, no longer than `lifetime`: the queue never pops open out of nowhere later. Pure.
public struct BuildQueueRequest: Equatable, Sendable {
    public static let lifetime: Duration = .seconds(30)

    public enum Answer: Equatable, Sendable {
        case wait
        /// Too late, or there is no card to open.
        case drop
        /// Shut down meanwhile: only the list.
        case list
        case simulator(String)
    }

    public let simulator: String
    private let deadline: ContinuousClock.Instant

    public init(simulator: String, now: ContinuousClock.Instant) {
        self.simulator = simulator
        deadline = now + Self.lifetime
    }

    /// `snapshot.simulators` is nil until the daemon's first look.
    public func answer(isLive: Bool, snapshot: SlotSnapshot, now: ContinuousClock.Instant) -> Answer {
        guard now < deadline else { return .drop }
        guard isLive, let simulators = snapshot.simulators else { return .wait }
        guard BuildQueueSummary.isVisible(snapshot) else { return .drop }
        return simulators.contains { $0.udid == simulator } ? .simulator(simulator) : .list
    }
}
