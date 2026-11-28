import Foundation
import PercolatorProtocol

/// The host's "Agents start sessions" row (#1069, ADR 0032, Settings > Agents): the daemon's `sessions.planApproval` as
/// published, else the built-in `ask`.
public struct PlanApprovalSetting: Equatable, Sendable {
    public let value: PlanApproval

    public init(host: HostSettings?) {
        value = host?.planApproval ?? .ask
    }

    /// The value a picker edit writes; nil when it is already what applies.
    public func write(_ next: PlanApproval) -> PlanApproval? { next == value ? nil : next }
}

/// The host's "Live child sessions per session" row (#1069): `sessions.maxLiveChildren` as published, else the built-in.
public struct LiveChildrenSetting: Equatable, Sendable {
    public static let range = LiveChildrenCap.range

    /// The cap in force, always inside `range`.
    public let cap: Int

    public init(host: HostSettings?) {
        cap = LiveChildrenCap.clamped(host?.maxLiveChildren ?? LiveChildrenCap.defaultValue)
    }

    /// The value a stepper edit writes; nil when it is already what applies.
    public func write(_ value: Int) -> Int? {
        let next = LiveChildrenCap.clamped(value)
        return next == cap ? nil : next
    }
}

/// A project's plan approval picker (#1069): the host's setting or the project's own override.
public enum ProjectPlanApprovalChoice: Hashable, Sendable, CaseIterable {
    case host, ask, allow

    public init(_ override: PlanApproval?) {
        switch override {
        case nil: self = .host
        case .ask: self = .ask
        case .allow: self = .allow
        }
    }

    /// What `project.setPlanApproval` sends.
    public var override: PlanApproval? {
        switch self {
        case .host: nil
        case .ask: .ask
        case .allow: .allow
        }
    }
}
