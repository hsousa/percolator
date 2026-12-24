import Foundation
import PercolatorProtocol

extension SpawnPlan {
    /// What a plan starts: child sessions, agents in the asking session itself (#1454), or both.
    public enum Contents: Sendable { case sessions, agents, mixed }

    public var contents: Contents {
        let agents = items.count(where: \.isAgent)
        return agents == 0 ? .sessions : agents == items.count ? .agents : .mixed
    }

    /// The parent row menu's line (#1069): "Plan: 2 of 5 sessions left", or "Plan waiting for you (3 sessions)".
    public var menuLabel: String {
        let count = items.count
        if isPending {
            return switch contents {
            case .sessions: if count == 1 { String(localized: "Plan waiting for you (1 session)") } else { String(localized: "Plan waiting for you (\(count) sessions)") }
            case .agents: if count == 1 { String(localized: "Plan waiting for you (1 agent)") } else { String(localized: "Plan waiting for you (\(count) agents)") }
            case .mixed: String(localized: "Plan waiting for you (\(count) sessions and agents)")
            }
        }
        let left = unspentItems.count
        return switch contents {
        case .sessions: if count == 1 { String(localized: "Plan: \(left) of 1 session left") } else { String(localized: "Plan: \(left) of \(count) sessions left") }
        case .agents: if count == 1 { String(localized: "Plan: \(left) of 1 agent left") } else { String(localized: "Plan: \(left) of \(count) agents left") }
        case .mixed: String(localized: "Plan: \(left) of \(count) sessions and agents left")
        }
    }
}
