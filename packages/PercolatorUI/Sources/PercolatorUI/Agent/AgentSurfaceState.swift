import Observation
import PercolatorProtocol

/// An agent surface's per-agent view state (ADR 0016): what is in flight or must come back when the surface shows the
/// agent again. One per (window, agent), owned by the window's host model beside its `ComposerDraft`; memory only,
/// dropped with its agent, session, host and window. State that is the same for every agent stays `@State` in the views.
@MainActor @Observable
public final class AgentSurfaceState {
    /// Bumped on every send from the surface (composer, Retry, a queued message's Send now): the transcript re-pins
    /// to the bottom; a draft's send (`ComposerDraft.Hooks.didSend`, #800) too, shown or not.
    public private(set) var followRequest = 0
    /// Bumped by the Jump to latest pill.
    private(set) var jumpRequest = 0
    /// The composer's text, selection, notice, sends and draft write (#792).
    @ObservationIgnored let composer: ComposerModel
    /// The status bar's pick in flight and usage popover (#794).
    @ObservationIgnored let statusBar = StatusBarState()
    /// A failed gauge-menu command (#935): shown as a toast, never in the composer's notice.
    @ObservationIgnored let toast = ActionToastModel()
    /// Where the transcript was left: position, pin, expanded rows (#795).
    @ObservationIgnored let transcript = TranscriptMemory()

    public convenience init() { self.init(composer: ComposerModel()) }

    init(composer: ComposerModel) { self.composer = composer }

    /// Asks the agent's transcript to re-pin and scroll to the bottom.
    public func follow() { followRequest += 1 }

    /// Asks the agent's transcript to jump to its latest output.
    public func jump() { jumpRequest += 1 }

    /// Puts what a queued message's Edit took into the agent's composer (`ComposerModel.restore`), shown or not. False
    /// (nothing changes) when the message was already dispatched or gone.
    @discardableResult
    func insert(taking taken: QueueTaken?, in target: ComposerModel.Target) -> Bool {
        guard let insertion = AgentSurfaceRules.insertion(taking: taken) else { return false }
        composer.restore(insertion, in: target)
        return true
    }
}
