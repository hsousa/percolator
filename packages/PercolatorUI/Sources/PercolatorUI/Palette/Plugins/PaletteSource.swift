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
    /// The providers whose host defaults can be set, in the host's order.
    func agentDefaults(on host: HostRef) -> [PaletteAgentDefaults]
    /// `files.search` in `session` on `host`: workspace-relative paths; nil when it failed (nothing to show).
    func searchFiles(_ query: String, in session: SessionID, on host: HostRef) async -> [String]?
    /// `history.search` on `host`; nil when it failed (nothing to show).
    func searchHistory(_ params: HistorySearchParams, on host: HostRef) async -> [HistorySearchHit]?
}

/// What the built-in plugins' rows do (#865). The app performs them on its windows, stores and Settings.
@MainActor public protocol PaletteActions: AnyObject {
    /// Shows `session` (its host first) in this window, or in a new one.
    func open(session: SessionID, on host: HostRef, newWindow: Bool)
    func newTerminal(in session: SessionID, on host: HostRef)
    /// New Session's page on `project` (its host first), pushed in this palette (#866); nil = nothing to show.
    func newSession(in project: ProjectID, on host: HostRef) -> PalettePage?
    /// Rename Session's page for `session` (its host first), pushed in this palette (#867); nil = nothing to show.
    func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage?
    /// Whether Fork Session… applies to `session`: its focused (else first) agent can fork and has a forkable reply (#917).
    func canFork(_ session: Session, on host: HostRef) -> Bool
    /// Fork Session's page for `session` at that reply (its host first), pushed in this palette (#917); nil = nothing to show.
    func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage?
    /// Add Project's page on `host` (its host first), pushed in this palette (#916); nil = nothing to show.
    func addProject(on host: HostRef) -> PalettePage?
    func openProjectSettings(of project: ProjectID, on host: HostRef)
    /// Archive, after the palette's confirm step (the app's own refusal dialogs still apply).
    func archive(session: SessionID, on host: HostRef)
    /// Ends the session's spawn plan (#1069): its agent asks the person again before starting another session.
    func revokeSpawnPlan(session: SessionID, on host: HostRef)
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
}

/// Localized palette text.
func paletteText(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
