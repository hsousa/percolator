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
/// workspace (and the agent surface in it) serves every session the window shows without one's dots, popover or
/// alerts showing over another's.
@MainActor @Observable
public final class WorkspaceViewState {
    /// Revealed tabs not shown since (#67): the dots.
    public var unseen: Set<Surface> = []
    /// The side or bottom region picked last: the secondary column's (regular width).
    public var lastSecondary: LayoutRegion?
    /// The tabs popover is up.
    public var showsTabs = false
    /// The next popover opens on its New Tab page (the empty state's button).
    public var startsOnNewTab = false
    public var errorMessage: String?
    public var confirmingClose: TabCloseConfirmation?

    public init() {}
}

/// An iOS window's view state kept outside the views (ADR 0016, #796): per agent (`surfaces`, `tasks(for:)`) and per
/// session (`workspace(for:)`), for the shown host only. Memory only: a new scene starts empty.
@MainActor
public final class SceneViewMemory {
    public let surfaces = AgentSurfaceStates()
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
        tasksModels.removeAll()
    }

    private var hasShownHost = false

    /// The shown host's live sessions (while connected): the state of other sessions and their agents drops.
    public func retain(sessions: [Session]) {
        let ids = Set(sessions.map(\.id))
        workspaces = workspaces.filter { ids.contains($0.key) }
        let agents = Set(sessions.flatMap(\.agents).map(\.id))
        surfaces.retain(agents: agents)
        tasksModels = tasksModels.filter { agents.contains($0.key) }
    }
}
