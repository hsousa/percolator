import PercolatorProtocol
import SwiftUI

/// Where a transcript host finds its agent's layout store (ADR 0014): the host's `TranscriptLayoutStores` and the agent.
/// The store is looked up per use, never kept: a dropped agent's next lookup starts a fresh one.
public struct TranscriptLayoutSource: Equatable, Sendable {
    let stores: TranscriptLayoutStores
    let agent: AgentID

    init(stores: TranscriptLayoutStores, agent: AgentID) {
        self.stores = stores
        self.agent = agent
    }

    /// `agent`'s transcript layouts in `scope`.
    @MainActor public init(scope: HostScope, agent: AgentID) {
        self.init(stores: scope.transcriptLayouts, agent: agent)
    }

    /// The agent's store, made if none: for asking it to lay out.
    @MainActor var store: TranscriptLayoutStore { stores.store(for: agent) }

    /// The agent's store if it has one: for reading (a read must not bring back a store its session's stop dropped).
    @MainActor var existingStore: TranscriptLayoutStore? { stores.existing(agent) }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.stores === rhs.stores && lhs.agent == rhs.agent }
}

private struct TranscriptLayoutSourceKey: EnvironmentKey { static let defaultValue: TranscriptLayoutSource? = nil }

extension EnvironmentValues {
    /// The agent's transcript layout store (ADR 0014); nil: the transcript keeps a store of its own.
    public var transcriptLayouts: TranscriptLayoutSource? {
        get { self[TranscriptLayoutSourceKey.self] }
        set { self[TranscriptLayoutSourceKey.self] = newValue }
    }
}

extension EnvironmentValues {
    /// The rows are a warm session's catch-up (`AgentSession.isCatchingUp`, #637): what arrived while no view showed it.
    /// The transcript shows them at once, as loaded history: no fade, sweep, spring or slide.
    @Entry public var transcriptCatchesUp = false
}
