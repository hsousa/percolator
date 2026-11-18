import Observation
import PercolatorProtocol

/// An agent surface's per-agent view state (ADR 0016): what is in flight or must come back when the surface shows the
/// agent again. One per (window, agent), owned by the window's host model beside its `ComposerDraft`; memory only,
/// dropped with its agent, session, host and window. State that is the same for every agent stays `@State` in the views.
@MainActor @Observable
public final class AgentSurfaceState {
    /// Bumped on every send from the surface (composer, Retry, a queued message's Send now): the transcript re-pins
    /// to the bottom.
    private(set) var followRequest = 0
    /// Bumped by the Jump to latest pill.
    private(set) var jumpRequest = 0
    /// A queued message's text taken back by Edit, for the composer to put in. The composer applies it when it
    /// changes under it: a take answered while no composer shows the agent is not applied by a later one (as before
    /// this object held it; #792 makes it consumed).
    private(set) var composerInsertion: ComposerInsertion?

    public init() {}

    /// Asks the agent's transcript to re-pin and scroll to the bottom.
    public func follow() { followRequest += 1 }

    /// Asks the agent's transcript to jump to its latest output.
    public func jump() { jumpRequest += 1 }

    /// Hands the composer what a queued message's Edit took (`AgentSurfaceRules.insertion`). False (nothing changes)
    /// when the message was already dispatched or gone.
    @discardableResult
    func insert(taking taken: QueueTaken?) -> Bool {
        guard let insertion = AgentSurfaceRules.insertion(taking: taken, after: composerInsertion) else { return false }
        composerInsertion = insertion
        return true
    }
}
