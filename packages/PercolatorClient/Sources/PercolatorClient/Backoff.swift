import Foundation

/// Delays between reconnect attempts: `initial`, doubling each time, never more than `maximum`.
public struct Backoff: Sendable, Equatable {
    public var initial: Duration
    public var maximum: Duration

    public init(initial: Duration, maximum: Duration) {
        self.initial = initial
        self.maximum = maximum
    }

    public static let standard = Backoff(initial: .milliseconds(500), maximum: .seconds(10))

    /// `attempt` counts from 1 (the wait after the first failure).
    public func delay(forAttempt attempt: Int) -> Duration {
        let exponent = Double(min(max(attempt, 1) - 1, 30))
        return min(initial * pow(2, exponent), maximum)
    }
}
