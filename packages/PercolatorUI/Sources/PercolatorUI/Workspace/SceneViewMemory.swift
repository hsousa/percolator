import Observation
import PercolatorClient
import PercolatorProtocol

/// A window's `AgentSurfaceState`s (ADR 0016): one per agent, the same object on every ask until the agent is gone.
/// Memory only; the owner drops them with their agent (`retain`) and on a host switch (`removeAll`). Both apps: the Mac's
/// `SceneModel`, iOS's `SceneViewMemory`.
@MainActor
public final class AgentSurfaceStates {
    private var states: [AgentID: AgentSurfaceState] = [:]

    public init() {}

    /// `agent`'s state, made the first time it is asked for.
    public func state(for agent: AgentID) -> AgentSurfaceState {
        if let state = states[agent] { return state }
        let state = AgentSurfaceState()
        states[agent] = state
        return state
    }

    /// Drops the states of agents not in `agents`.
    public func retain(agents: Set<AgentID>) {
        states = states.filter { agents.contains($0.key) }
    }

    public func removeAll() { states.removeAll() }
}

/// One session's workspace view state (iOS `SessionWorkspace`, #796): kept with the session, not the view, so one
/// workspace (and the agent surface in it) serves every session the window shows without one's dots, sheet or
/// alerts showing over another's.
@MainActor @Observable
public final class WorkspaceViewState {
    /// Revealed tabs not shown since (#67): the dots.
    public var unseen: Set<Surface> = []
    /// The side or bottom region picked last: the secondary column's (regular width).
    public var lastSecondary: LayoutRegion?
    public var errorMessage: String?
    public var confirmingClose: TabCloseConfirmation?
    /// The window's review of the session's diff (#441: scope, Viewed, collapse, Wrap Lines); nil until its Diff tab shows.
    public var diffReview: DiffReviewState?
    /// The split's right share while the divider is dragged (#1263); stored in `ClientSceneState` on release.
    public var dragFraction: Double?
    /// The simulator or browser tab shown full screen (#1266, the title menu's Full Screen); nil = none. This device's
    /// only: the daemon layout is never written.
    public var fullScreen: Surface?
    /// Where the nav bar's title area starts and the divider stands, in window points: the right half's title menu
    /// starts at the divider.
    public var titleAreaMinX = 0.0
    public var dividerX = 0.0
    /// The detail's centre in window points, safe area included (#1284): where the nav bar centres the one pane's title.
    public var detailMidX: Double?
    /// Where the split's right pane ends (#1284): the right half of the title area ends there.
    public var rightPaneMaxX = 0.0
    /// Each pane's nav-bar controls (#1264) as its surface published them, with the surface that did (the one pane is
    /// `.left`).
    private var paneBars: [SplitSide: (surface: Surface?, content: PaneBarContent)] = [:]

    public init() {}

    /// `side`'s controls while it still shows the surface that published them; nil otherwise.
    public func paneBar(for side: SplitSide, showing surface: Surface?) -> PaneBarContent? {
        paneBars[side].flatMap { $0.surface != nil && $0.surface == surface ? $0.content : nil }
    }

    /// Stores what `side`'s pane received, under the surface the controls name (`PaneBarContent.surface`; untagged ones
    /// match no tab).
    public func setPaneBar(_ content: PaneBarContent?, for side: SplitSide) {
        paneBars[side] = content.map { ($0.surface, $0) }
    }

    /// Drops `side`'s controls, or every side's (the session left the window's workspace).
    public func clearPaneBars(_ side: SplitSide? = nil) {
        if let side { paneBars[side] = nil } else { paneBars.removeAll() }
    }
}

/// An iOS window's view state kept outside the views (ADR 0016, #796): per agent (`surfaces`, `tasks(for:)`) and per
/// session (`workspace(for:)`), for the shown host only. Memory only: a new scene starts empty.
@MainActor
public final class SceneViewMemory {
    public let surfaces = AgentSurfaceStates()
    /// Notes mode per browser tab (#1647).
    public let notes = PageNotesModels()
    private var workspaces: [SessionID: WorkspaceViewState] = [:]
    private var host: HostRef?

    public init() {}

    /// `session`'s workspace state, made the first time it is asked for.
    public func workspace(for session: SessionID) -> WorkspaceViewState {
        if let state = workspaces[session] { return state }
        let state = WorkspaceViewState()
        workspaces[session] = state
        return state
    }

    /// `agent`'s Tasks tab state (selection, cleared rows, polled output, #926), made the first time it is asked for.
    public func tasks(for agent: AgentID) -> TasksModel {
        if let model = tasksModels[agent] { return model }
        let model = TasksModel()
        tasksModels[agent] = model
        return model
    }

    private var tasksModels: [AgentID: TasksModel] = [:]

    // MARK: Editors (#1173)

    /// A text preview's editor this window shows: Go to Line (palette `:`, ⌘L, the keyboard's button) acts on it.
    public struct ActiveEditor {
        public let tab: PreviewTabID
        public let session: SessionID
        public let document: EditorDocument
        /// The file's name, shown under the palette's row.
        public let name: String

        public init(tab: PreviewTabID, session: SessionID, document: EditorDocument, name: String) {
            self.tab = tab
            self.session = session
            self.document = document
            self.name = name
        }
    }

    /// The preview tabs' places while off screen (#1222): stored as a tab's editor goes, recalled when it shows again.
    public let editorPlaces = EditorPlaceMemory()
    /// The editors that took the caret, the last first; each leaves as its view goes.
    private var focusedEditors: [ActiveEditor] = []

    /// `editor` took the caret: it is the one Go to Line acts on.
    public func activate(_ editor: ActiveEditor) {
        focusedEditors.removeAll { $0.document === editor.document }
        focusedEditors.insert(editor, at: 0)
    }

    /// `document`'s view went away: the editor focused before it (still shown) takes over.
    public func deactivate(_ document: EditorDocument) {
        focusedEditors.removeAll { $0.document === document }
    }

    /// The editor focused last whose view is attached, while `session` is the one shown; nil elsewhere.
    public func activeEditor(in session: SessionID?) -> ActiveEditor? {
        focusedEditors.first { $0.session == session && $0.document.host != nil }
    }

    /// Each shown preview tab's editor (#1227, the Mac's `SceneModel.setEditor`): an agent's range goes to it.
    private var editors: [PreviewTabID: EditorDocument] = [:]
    /// An agent's range for a text tab whose editor isn't up: handed over in `setEditor`, dropped with the tab or host.
    private var pendingEditorReveals: [PreviewTabID: EditorLineRange] = [:]

    /// `tab`'s view holds `document` now; a range parked for the tab goes to it.
    public func setEditor(_ document: EditorDocument, for tab: PreviewTabID) {
        editors[tab] = document
        if let range = pendingEditorReveals.removeValue(forKey: tab) { document.reveal(range) }
    }

    /// `document` left its tab (a newer one for the tab stays).
    public func removeEditor(_ document: EditorDocument, for tab: PreviewTabID) {
        if editors[tab] === document { editors[tab] = nil }
    }

    /// A `layout.revealed` (#1174) this window took (`ClientSceneState.reveal` selected its tab): its range goes to the
    /// preview tab's editor, at once when it is up, else parked for the tab's next one. An image or PDF parks nothing.
    public func revealSelection(of reveal: LayoutRevealParams, in session: Session) {
        guard let range = reveal.selection, case .preview(let tab) = reveal.surface else { return }
        if let editor = editors[tab] { return editor.reveal(range) }
        let path = session.previewTabs?.first { $0.id == tab }?.path
        if let path, FilePreviewPresentation.opensEditor(path: path) { pendingEditorReveals[tab] = range }
    }

    /// The window shows `host` now: another host than before drops everything (its ids are another daemon's). The first
    /// one keeps what was made before it was reported (a restored selection draws first; nothing redraws on a drop here).
    public func show(host: HostRef?) {
        guard host != self.host else { return }
        let first = self.host == nil && !hasShownHost
        self.host = host
        hasShownHost = true
        guard !first else { return }
        workspaces.removeAll()
        surfaces.removeAll()
        notes.removeAll()
        tasksModels.removeAll()
        focusedEditors.removeAll()
        // `editors` stays: each view removes its own (host-qualified ids), and a new host's may register before this.
        pendingEditorReveals.removeAll()
    }

    private var hasShownHost = false

    /// The shown host's live sessions (while connected): the state of other sessions and their agents drops.
    public func retain(sessions: [Session]) {
        let ids = Set(sessions.map(\.id))
        workspaces = workspaces.filter { ids.contains($0.key) }
        // A closed agent keeps its state for a reopen.
        let agents = Set(sessions.flatMap(\.ownedAgents).map(\.id))
        surfaces.retain(agents: agents)
        tasksModels = tasksModels.filter { agents.contains($0.key) }
        notes.retain(tabs: Set(sessions.flatMap { $0.browserTabs ?? [] }.map(\.id)))
        let tabs = Set(sessions.flatMap { $0.previewTabs ?? [] }.map(\.id))
        pendingEditorReveals = pendingEditorReveals.filter { tabs.contains($0.key) }
    }
}
