import Foundation
import PercolatorClient
import PercolatorProtocol

/// One provider's host defaults as the palette's Settings rows offer them (#865): what the host lists for it, its model
/// catalog and the defaults set now.
public struct PaletteAgentDefaults: Sendable {
    public let provider: ProviderID
    public let info: ProviderInfo?
    public let catalog: [ModelInfo]
    public let current: AgentSettings

    public init(provider: ProviderID, info: ProviderInfo?, catalog: [ModelInfo], current: AgentSettings) {
        self.provider = provider
        self.info = info
        self.catalog = catalog
        self.current = current
    }

    public var name: String {
        if let info { return ProviderDisplay.name(for: info) }
        return provider == .claude ? ProviderDisplay.claudeName : provider.rawValue
    }
}

/// A Settings window pane the palette opens (the app's own list: panes are app-defined).
public struct PaletteSettingsPane: Hashable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String?
    public let keywords: [String]

    public init(id: String, title: String, symbol: String? = nil, keywords: [String] = []) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.keywords = keywords
    }
}

/// What the built-in plugins read, per host (#865). The app answers from its host stores; tests from fixtures.
@MainActor public protocol PaletteSource: AnyObject {
    /// The host's sessions (any status: plugins pick).
    func sessions(on host: HostRef) -> [Session]
    func projects(on host: HostRef) -> [Project]
    /// The host's spaces (#1581); nil with fewer than two, or where the app doesn't show them.
    func spaces(on host: HostRef) -> PaletteSpaces?
    /// `agent` of `session` (#1318); nil while the host isn't connected or the agent is gone.
    func agent(_ agent: AgentID, in session: Session, on host: HostRef) -> PaletteAgent?
    /// The providers whose host defaults can be set, in the host's order.
    func agentDefaults(on host: HostRef) -> [PaletteAgentDefaults]
    /// `files.search` in `session` on `host`: workspace-relative paths; nil when it failed (nothing to show).
    func searchFiles(_ query: String, in session: SessionID, on host: HostRef) async -> [String]?
    /// `history.search` on `host`; nil when it failed (nothing to show).
    func searchHistory(_ params: HistorySearchParams, on host: HostRef) async -> [HistorySearchHit]?
    /// The built-in tabs this host opens in `session` (Open…, #1428), in its order.
    func openKinds(in session: SessionID, on host: HostRef) -> [PaletteOpenKind]
    /// `id` as the host has it now, a project's workspace too: its layout says where Open…'s tabs land. Nil (the default):
    /// this app doesn't preview it.
    func openSession(_ id: SessionID, on host: HostRef) -> Session?
    /// The agent whose tab Open…'s Background Tasks opens in `session`; nil = none offers tasks.
    func tasksAgent(in session: SessionID, on host: HostRef) -> AgentID?
    /// `panel.list` in `session` on `host` (#1428); nil when it failed (nothing to show).
    func panels(in session: SessionID, on host: HostRef) async -> [PanelInfo]?
}

public extension PaletteSource {
    func openSession(_ id: SessionID, on host: HostRef) -> Session? { nil }
    func tasksAgent(in session: SessionID, on host: HostRef) -> AgentID? { nil }
}

/// What a host's `PaletteActions` can do beyond the actions every host performs (#1082): plugins drop the rows' actions
/// it lacks (never a no-op action, no `#if` in plugins).
public struct PaletteCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Shows a session in another window (Mac: a window; iPad: a scene; iPhone: none).
    public static let newWindow = PaletteCapabilities(rawValue: 1 << 0)
    /// Reveals a This Mac path in Finder.
    public static let revealInFinder = PaletteCapabilities(rawValue: 1 << 1)

    /// New Session's page (`PaletteActions.newSession`).
    public static let newSession = PaletteCapabilities(rawValue: 1 << 2)
    /// Rename Session's page.
    public static let renameSession = PaletteCapabilities(rawValue: 1 << 3)
    /// Add Project's page.
    public static let addProject = PaletteCapabilities(rawValue: 1 << 4)

    /// New Agent's and Rename Agent's pages (#1454).
    public static let agents = PaletteCapabilities(rawValue: 1 << 5)

    public static let all: PaletteCapabilities = [.newWindow, .revealInFinder, .newSession, .renameSession, .addProject, .agents]
}

/// What the built-in plugins' rows do (#865). The app performs them on its windows, stores and Settings.
@MainActor public protocol PaletteActions: AnyObject {
    /// What this host can do of the optional actions (default: everything, the Mac).
    var capabilities: PaletteCapabilities { get }
    /// Shows `session` (its host first) in this window, or in a new one.
    func open(session: SessionID, on host: HostRef, newWindow: Bool)
    func newTerminal(in session: SessionID, on host: HostRef)
    /// New Session's page on `project` (its host first), pushed in this palette (#866); nil = nothing to show.
    func newSession(in project: ProjectID, on host: HostRef) -> PalettePage?
    /// New Agent's page for `session` (its host first), its tab to open in `region` (nil: main), pushed in this palette
    /// (#1454); nil = nothing to show.
    func newAgent(in session: SessionID, region: LayoutRegion?, on host: HostRef) -> PalettePage?
    /// Rename Agent's page (#1454), as `renameSession`.
    func renameAgent(_ agent: AgentID, in session: SessionID, on host: HostRef) -> PalettePage?
    /// Rename Session's page for `session` (its host first), pushed in this palette (#867); nil = nothing to show.
    func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage?
    /// Whether Fork Session… applies to `session`: its focused (else default) agent can fork and has a forkable reply (#917).
    func canFork(_ session: Session, on host: HostRef) -> Bool
    /// Fork Session's page for `session` at that reply (its host first), pushed in this palette (#917); nil = nothing to show.
    func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage?
    /// Add Project's page on `host` (its host first), pushed in this palette (#916); nil = nothing to show.
    func addProject(on host: HostRef) -> PalettePage?
    /// Shows `space` (its host first) in this window (#1581).
    func showSpace(_ space: SpaceID, on host: HostRef)
    /// Moves `project` to the end of `space` (#1581); a refusal shows as the app's error.
    func moveProject(_ project: ProjectID, to space: SpaceID, on host: HostRef)
    func openProjectSettings(of project: ProjectID, on host: HostRef)
    /// Whether Set Up Project… applies to `project` (#1383): `DaemonStore.canSetUp` on its host.
    func canSetUp(_ project: Project, on host: HostRef) -> Bool
    /// Opens the project's setup chat (its host first), started when none is open; a refusal shows as the app's error.
    func setUp(_ project: ProjectID, on host: HostRef)
    /// Archive, after the palette's confirm step (the app's own refusal dialogs still apply).
    func archive(session: SessionID, on host: HostRef)
    /// Interrupts every agent's turn in the session (#439, `session.stop`); offered only per `SessionControls.canStop`.
    func stopSession(_ session: SessionID, on host: HostRef)
    /// Remove Project… (#439): the app's own confirmation (`RemoveProjectConfirmation`) asks first.
    func removeProject(_ project: ProjectID, on host: HostRef)
    /// Ends the session's spawn plan (#1069): its agent asks the person again before starting another session.
    func revokeSpawnPlan(session: SessionID, on host: HostRef)
    /// Whether Run Setup Again applies to `session` (#1374): `DaemonStore.canRunSetup` on its host.
    func canRunSetup(_ session: Session, on host: HostRef) -> Bool
    /// Runs the project's worktree setup again in `session` (#1374); a refusal shows as the app's error.
    func runSetup(session: SessionID, on host: HostRef)
    /// A model, effort or mode pick, Compact or Clear for the window session's agent (#1318).
    func run(_ command: PaletteAgentCommand, agent: AgentID, on host: HostRef)
    func copy(_ text: String)
    /// A path on This Mac.
    func revealInFinder(_ path: String)
    func openSettings(pane: String)
    func openHostSettings(_ host: HostRef)
    /// Sets (nil: removes) a provider's host default.
    func setAgentDefault(_ field: HostSettingKey.AgentDefaultField, _ value: String?, provider: ProviderID, on host: HostRef)
    /// A workspace file: a preview tab, or revealed in the Files tab.
    func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool)
    /// Shows the agent's tab (its session and host first) and scrolls its transcript to `target`.
    func openTranscript(_ target: TranscriptTarget, agent: AgentID, in session: SessionID, on host: HostRef)
    /// Opens (or shows, for one already open) a `kind` tab in `region` (nil: `SessionLayout.openingRegion`'s choice,
    /// #1428); a refusal shows as the app's error.
    func open(_ kind: PaletteOpenKind, region: LayoutRegion?, in session: SessionID, on host: HostRef)
    /// `panel.open` of `panel` with `props` in `region` (nil: the daemon's choice), shown once open (#1428): the refusal's
    /// text, or nil. Never shows the error itself.
    func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in session: SessionID, on host: HostRef) async -> String?
    /// Shows `message` as the app's error (a refusal after the palette closed).
    func showError(_ message: String)
}

public extension PaletteActions {
    var capabilities: PaletteCapabilities { .all }
}

/// Localized palette text.
func paletteText(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
