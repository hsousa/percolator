import Foundation
import PercolatorProtocol

/// What the unavailable-provider banner offers for moving an agent to another provider (#457), as the daemon's
/// `agent.setProvider` decides it. Pure.
public enum ProviderSwitchOffer: Equatable, Sendable {
    /// No other provider can run here (or the agent is in a terminal): nothing to switch to.
    case none
    /// The agent has no conversation: switch in place to any of these.
    case inPlace([ProviderInfo])
    /// A project home's started agent: switching clears its conversation first (asks before), to any of these.
    case clearing([ProviderInfo])
    /// A started conversation outside a home: it can't move; New Session… is the way.
    case locked

    /// The offer for `agent` given the host's raw provider list (`DaemonStore.providers`): the other available providers,
    /// in the host's order. A session with another agent offers nothing (the daemon refuses: the pin would change under it).
    public static func offer(for agent: Agent, in session: Session, isHome: Bool, providers: [ProviderInfo]) -> ProviderSwitchOffer {
        guard agent.mode == .rendered, session.agents.count == 1 else { return .none }
        let targets = providers.filter { $0.available && $0.id != agent.resolvedProvider }
        let started = agent.conversationID != nil || !agent.previousConversationIDs.isEmpty
        switch (started, isHome) {
        case (false, _): return targets.isEmpty ? .none : .inPlace(targets)
        case (true, true): return targets.isEmpty ? .none : .clearing(targets)
        case (true, false): return .locked
        }
    }

    /// The providers on offer (empty for `.none`/`.locked`).
    public var targets: [ProviderInfo] {
        switch self {
        case let .inPlace(targets), let .clearing(targets): targets
        case .none, .locked: []
        }
    }
}
