import Foundation
import PercolatorProtocol

/// The host's "Sessions an agent may start without asking" row (#940, ADR 0023, Settings > Agents): the daemon's
/// `sessions.spawnBudget` as published, else the built-in.
public struct SpawnBudgetSetting: Equatable, Sendable {
    public static let range = 1...SpawnBudget.ceiling

    /// The total in force, always inside `range`.
    public let total: Int

    public init(host: HostSettings?) {
        total = Self.clamped(host?.spawnBudget ?? SpawnBudget.defaultMax)
    }

    public static func clamped(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    /// The value a stepper edit writes; nil when it is already what applies.
    public func write(_ value: Int) -> Int? {
        let next = Self.clamped(value)
        return next == total ? nil : next
    }
}
