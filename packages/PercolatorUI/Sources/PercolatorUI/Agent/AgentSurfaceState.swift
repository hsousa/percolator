import Foundation
import Observation
import PercolatorClient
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
    /// The jump asked for and not yet done.
    private(set) var jumpToRow: JumpToRow?
    /// The row the last jump found, for the transcript to scroll to.
    private(set) var reveal: TranscriptReveal?

    struct JumpToRow: Equatable {
        let id = UUID()
        let target: TranscriptTarget
    }

    /// The composer's text, selection, notice, sends and draft write (#792).
    @ObservationIgnored let composer: ComposerModel
    /// The status bar's pick in flight and usage popover (#794).
    @ObservationIgnored let statusBar = StatusBarState()
    /// A panel's `composer.insert`s (#1425) not yet put into the composer: the agent surface applies them with its draft
    /// (`takeInsertions`) when it shows this agent; `insertionRequest` is bumped for each.
    @ObservationIgnored private var pendingInsertions: [ComposerInsertion] = []
    public private(set) var insertionRequest = 0
    /// A failed gauge-menu command (#935): shown as a toast, never in the composer's notice.
    @ObservationIgnored let toast = ActionToastModel()
    /// Where the transcript was left: position, pin, expanded rows (#795).
    @ObservationIgnored let transcript = TranscriptMemory()

    /// The cards of the projects asked for (#1732), by request: what the person changed on them.
    @ObservationIgnored private var projectRequests: [String: ProjectRequestModel] = [:]
    /// The location picker over the chat, opened from one of them.
    var locationPicker: LocationPickerModel?

    /// The card's model for `pending`, made once; the ones of requests that are gone from `all` go.
    func projectRequest(_ pending: PendingProjectRequest, in all: AgentProjectRequests) -> ProjectRequestModel? {
        if projectRequests.keys.contains(where: { id in !all.pending.contains { $0.id == id } }) {
            projectRequests = projectRequests.filter { kept in all.pending.contains { $0.id == kept.key } }
        }
        if let known = projectRequests[pending.id] { return known }
        let model = all.makeModel?(pending)
        projectRequests[pending.id] = model
        return model
    }

    public convenience init() { self.init(composer: ComposerModel()) }

    init(composer: ComposerModel) { self.composer = composer }

    /// Asks the agent's transcript to re-pin and scroll to the bottom.
    public func follow() { followRequest += 1 }

    /// Asks the agent's transcript to jump to its latest output.
    public func jump() { jumpRequest += 1 }

    /// Asks the agent's transcript to load and show `target`; replaces a jump under way.
    public func show(_ target: TranscriptTarget) {
        jumpToRow = JumpToRow(target: target)
        reveal = nil
    }

    /// A jump ended; ignored unless it is still the one asked for. A cancelled one stays asked for.
    func finishJump(_ id: UUID, _ outcome: TranscriptJump.Outcome) {
        guard jumpToRow?.id == id else { return }
        switch outcome {
        case .found(let rowID): reveal = TranscriptReveal(rowID: rowID)
        case .unreachable: toast.show(String(localized: "That message can't be shown anymore.", bundle: #bundle))
        case .timedOut: toast.show(String(localized: "The transcript didn't load in time.", bundle: #bundle))
        case .cancelled: return
        }
        jumpToRow = nil
    }

    /// A panel's `composer.insert` for this agent (#1425): held until the agent surface shows it (`takeInsertions`).
    public func insert(_ insert: PanelComposerInsert) {
        pendingInsertions.append(.panel(insert))
        insertionRequest += 1
    }

    /// The held panel inserts, oldest first; none are held after.
    func takeInsertions() -> [ComposerInsertion] {
        defer { pendingInsertions.removeAll() }
        return pendingInsertions
    }

    /// Puts what a queued message's Edit took into the agent's composer (`ComposerModel.restore`), shown or not. False
    /// (nothing changes) when the message was already dispatched or gone.
    @discardableResult
    func insert(taking taken: QueueTaken?, in target: ComposerModel.Target) -> Bool {
        guard let insertion = AgentSurfaceRules.insertion(taking: taken) else { return false }
        composer.restore(insertion, in: target)
        return true
    }
}
