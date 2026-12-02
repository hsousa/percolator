import Foundation

/// When a link counts as dead (#842): the verdict half of `WebSocketTransport`'s liveness watchdog, a pure state machine
/// driven by interval ticks so it needs no clock. The transport pings once per `interval` and calls `heard()` for
/// anything at all that arrives (a pong, a ping, a message).
public struct LinkLiveness: Sendable, Equatable {
    /// Time between pings (and ticks).
    public static let interval: Duration = .seconds(15)
    /// Silent ticks that make a link dead: nothing at all for two intervals (30-45 s of silence).
    public static let silentTickLimit = 2
    /// How long an explicit check waits for any sign of life.
    public static let probeDeadline: Duration = .seconds(5)

    public enum Verdict: Sendable, Equatable {
        /// Alive so far: send a ping.
        case ping
        /// Nothing arrived for `silentTickLimit` intervals.
        case dead
    }

    /// The peer is known to be suspended (a phone reported `background`, #1196): silence never counts. Turned off, the
    /// deadline starts over.
    public var toleratesSilence = false

    private var heardSinceTick = true
    private var silentTicks = 0

    public init() {}

    /// Anything arrived from the peer.
    public mutating func heard() {
        heardSinceTick = true
    }

    /// One interval passed. `readerHeldUp`: our own reader isn't receiving (a handshake pause), so the silence is ours,
    /// not the peer's: it never counts and the deadline starts over.
    public mutating func tick(readerHeldUp: Bool) -> Verdict {
        let excused = readerHeldUp || toleratesSilence
        if heardSinceTick || excused {
            silentTicks = 0
        } else {
            silentTicks += 1
        }
        // An excused interval leaves the next one a fresh start, as if something had just been heard.
        heardSinceTick = excused
        return silentTicks >= Self.silentTickLimit ? .dead : .ping
    }
}
