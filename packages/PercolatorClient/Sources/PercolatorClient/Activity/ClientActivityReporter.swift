import Foundation
import PercolatorProtocol

/// One reading of the person's presence at this Mac (the app reads idle time, screen lock and notification permission).
public struct ActivitySample: Equatable, Sendable {
    public var secondsSinceInput: Double
    public var locked: Bool
    /// False only when the person denied notifications; nil = unknown.
    public var notificationsAllowed: Bool?

    public init(secondsSinceInput: Double, locked: Bool, notificationsAllowed: Bool?) {
        self.secondsSinceInput = secondsSinceInput
        self.locked = locked
        self.notificationsAllowed = notificationsAllowed
    }
}

/// Turns samples into coarse `client.activity` reports (#1127): active, idle after `idleAfter` without input, locked;
/// reported once at start and on every change of state or permission (timings: Protocol `ClientActivityRules`).
/// While active it re-reports every `refreshEvery` (`refresh: true`), so a host that saw the phone used after the
/// Mac's last report learns the person is back at the Mac within a minute.
@MainActor public final class ClientActivityReporter<C: Clock<Duration>> {
    private let clock: C
    private let sample: () -> ActivitySample
    private let report: (ClientActivityParams, _ refresh: Bool) -> Void
    private var current: ClientActivityParams?
    private var reportedAt: C.Instant?

    public init(
        clock: C, sample: @escaping () -> ActivitySample,
        report: @escaping (ClientActivityParams, _ refresh: Bool) -> Void
    ) {
        self.clock = clock
        self.sample = sample
        self.report = report
    }

    /// Samples every `pollInterval` until cancelled.
    public func run() async {
        while !Task.isCancelled {
            evaluate()
            try? await clock.sleep(for: ClientActivityRules.pollInterval)
        }
    }

    /// Samples now (also on a lock, unlock or permission change) and reports what changed.
    public func evaluate() {
        let reading = sample()
        let next = Self.params(for: reading)
        let instant = clock.now
        if let current, current.state == next.state, current.notificationsAllowed == next.notificationsAllowed {
            guard current.state == .active, let reportedAt, reportedAt.duration(to: instant) >= ClientActivityRules.refreshEvery else { return }
            self.reportedAt = instant
            report(current, true)
            return
        }
        current = next
        reportedAt = instant
        report(next, false)
    }

    /// The report a sample stands for.
    public static func params(for sample: ActivitySample) -> ClientActivityParams {
        let idleSeconds = Int(max(sample.secondsSinceInput, 0))
        if sample.locked { return ClientActivityParams(state: .locked, idleSeconds: idleSeconds, notificationsAllowed: sample.notificationsAllowed) }
        if sample.secondsSinceInput >= Double(ClientActivityRules.idleAfter.components.seconds) {
            return ClientActivityParams(state: .idle, idleSeconds: idleSeconds, notificationsAllowed: sample.notificationsAllowed)
        }
        return ClientActivityParams(state: .active, notificationsAllowed: sample.notificationsAllowed)
    }
}
