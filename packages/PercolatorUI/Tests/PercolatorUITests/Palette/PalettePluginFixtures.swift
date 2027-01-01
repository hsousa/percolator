import Foundation
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

/// Hosts, projects and sessions the plugin tests read (`FakePaletteSource`), and what their actions did (`FakePaletteActions`).
enum PaletteFixtures {
    static let studio = HostRef.remote("h-1")
    static let localID = HostID(rawValue: "mac")
    static let studioID = HostID(rawValue: "studio")
    static let hosts = [PaletteHost(ref: .local, name: "This Mac"), PaletteHost(ref: studio, name: "Studio")]

    static func context(session: SessionID? = nil, project: ProjectID? = nil, scope: PaletteHostScope? = nil) -> PaletteContext {
        var context = PaletteContext(windowHost: .local, hosts: hosts, session: session, project: project)
        if let scope { context.hostScope = scope }
        return context
    }

    /// Home, then Work: each project (its local id) in the space given.
    static func spaces(_ projects: [String: String], host: HostID = localID, shown: String? = "home") -> PaletteSpaces? {
        let ids = ["home", "work"].map { SpaceID(host: host, local: $0) }
        let layout = SidebarLayout(
            entries: projects.keys.sorted().map { .project(ProjectID(host: host, local: $0)) },
            spaces: zip(ids, ["Home", "Work"]).map { SidebarSpace(id: $0, name: $1) },
            projectSpaces: Dictionary(uniqueKeysWithValues: projects.map { (ProjectID(host: host, local: $0), SpaceID(host: host, local: $1)) }))
        return PaletteSpaces(layout: layout, shown: shown.map { SpaceID(host: host, local: $0) })
    }

    static func project(_ local: String, name: String, host: HostID = localID, path: String = "/Users/me/Code/app") -> Project {
        Project(id: ProjectID(host: host, local: local), name: name, path: path, isGitRepository: true)
    }

    static func session(
        _ local: String, name: String, project: String, host: HostID = localID, workspace: Workspace = .root,
        status: SessionStatus = .idle, git: GitSummary? = nil, activity: TimeInterval = 0, provider: ProviderID? = nil
    ) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: project), name: name, workspace: workspace,
            status: status, agents: [Agent(id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [], provider: provider)],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: activity), git: git)
    }
}

@MainActor final class FakePaletteSource: PaletteSource {
    var sessions: [HostRef: [Session]] = [:]
    var projects: [HostRef: [Project]] = [:]
    var defaults: [HostRef: [PaletteAgentDefaults]] = [:]
    var files: [String]? = []
    var agents: [AgentID: PaletteAgent] = [:]
    private(set) var searched: [String] = []

    var hits: [HostRef: [HistorySearchHit]] = [:]
    private(set) var historySearches: [HistorySearchParams] = []

    func searchHistory(_ params: HistorySearchParams, on host: HostRef) async -> [HistorySearchHit]? {
        historySearches.append(params)
        return hits[host] ?? []
    }

    func sessions(on host: HostRef) -> [Session] { sessions[host] ?? [] }
    func projects(on host: HostRef) -> [Project] { projects[host] ?? [] }
    var spaces: [HostRef: PaletteSpaces] = [:]
    func spaces(on host: HostRef) -> PaletteSpaces? { spaces[host] }
    func agent(_ agent: AgentID, in session: Session, on host: HostRef) -> PaletteAgent? { agents[agent] }
    func agentDefaults(on host: HostRef) -> [PaletteAgentDefaults] { defaults[host] ?? [] }

    func searchFiles(_ query: String, in session: SessionID, on host: HostRef) async -> [String]? {
        searched.append("\(query) in \(session) on \(host.rawValue)")
        return files
    }

    var kinds: [PaletteOpenKind] = []
    func openKinds(in session: SessionID, on host: HostRef) -> [PaletteOpenKind] { kinds }
    func openSession(_ id: SessionID, on host: HostRef) -> Session? { sessions[host]?.first { $0.id == id } }
    var tasksAgent: AgentID?
    func tasksAgent(in session: SessionID, on host: HostRef) -> AgentID? { tasksAgent }
    /// nil: `panel.list` failed.
    var panels: [PanelInfo]? = []
    private(set) var panelLists: [String] = []
    func panels(in session: SessionID, on host: HostRef) async -> [PanelInfo]? {
        panelLists.append("\(session) on \(host.rawValue)")
        return panels
    }
}

@MainActor final class FakePaletteActions: PaletteActions {
    var log: [String] = []
    var capabilities: PaletteCapabilities = .all

    func open(session: SessionID, on host: HostRef, newWindow: Bool) { log.append("open \(session) \(host.rawValue)\(newWindow ? " new" : "")") }
    func newTerminal(in session: SessionID, on host: HostRef) { log.append("terminal \(session)") }
    func newSession(in project: ProjectID, on host: HostRef) -> PalettePage? {
        log.append("new-session \(project) \(host.rawValue)")
        return nil
    }
    func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage? {
        log.append("rename \(session) \(host.rawValue)")
        return nil
    }
    func newAgent(in session: SessionID, region: LayoutRegion?, on host: HostRef) -> PalettePage? {
        log.append("new-agent \(region?.rawValue ?? "auto") \(session) \(host.rawValue)")
        return nil
    }
    func renameAgent(_ agent: AgentID, in session: SessionID, on host: HostRef) -> PalettePage? {
        log.append("rename-agent \(agent) \(session) \(host.rawValue)")
        return nil
    }
    var forkable: Set<SessionID> = []
    func canFork(_ session: Session, on host: HostRef) -> Bool { forkable.contains(session.id) }
    func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage? {
        log.append("fork \(session) \(host.rawValue)")
        return nil
    }
    func addProject(on host: HostRef) -> PalettePage? {
        log.append("add-project \(host.rawValue)")
        return nil
    }
    func showSpace(_ space: SpaceID, on host: HostRef) { log.append("show-space \(space) \(host.rawValue)") }
    func moveProject(_ project: ProjectID, to space: SpaceID, on host: HostRef) { log.append("move \(project) to \(space) \(host.rawValue)") }
    func openProjectSettings(of project: ProjectID, on host: HostRef) { log.append("project-settings \(project)") }
    var canSetUp = false
    func canSetUp(_ project: Project, on host: HostRef) -> Bool { canSetUp }
    func setUp(_ project: ProjectID, on host: HostRef) { log.append("set-up \(project) \(host.rawValue)") }
    func archive(session: SessionID, on host: HostRef) { log.append("archive \(session)") }
    func stopSession(_ session: SessionID, on host: HostRef) { log.append("stop \(session) \(host.rawValue)") }
    func removeProject(_ project: ProjectID, on host: HostRef) { log.append("remove-project \(project) \(host.rawValue)") }
    func revokeSpawnPlan(session: SessionID, on host: HostRef) { log.append("revokeSpawnPlan \(session)") }
    var setupRunnable: Set<SessionID> = []
    func canRunSetup(_ session: Session, on host: HostRef) -> Bool { setupRunnable.contains(session.id) }
    func runSetup(session: SessionID, on host: HostRef) { log.append("runSetup \(session) \(host.rawValue)") }
    var commands: [PaletteAgentCommand] = []
    func run(_ command: PaletteAgentCommand, agent: AgentID, on host: HostRef) {
        commands.append(command)
        log.append("agent \(agent) \(host.rawValue)")
    }
    func copy(_ text: String) { log.append("copy \(text)") }
    func revealInFinder(_ path: String) { log.append("finder \(path)") }
    func openSettings(pane: String) { log.append("settings \(pane)") }
    func openHostSettings(_ host: HostRef) { log.append("host-settings \(host.rawValue)") }

    func setAgentDefault(_ field: HostSettingKey.AgentDefaultField, _ value: String?, provider: ProviderID, on host: HostRef) {
        log.append("default \(provider.rawValue).\(field.rawValue)=\(value ?? "nil") \(host.rawValue)")
    }

    func openTranscript(_ target: TranscriptTarget, agent: AgentID, in session: SessionID, on host: HostRef) {
        log.append("transcript \(agent) \(session) \(host.rawValue) @\(target.position) \(target.terms.joined(separator: "+"))")
    }

    func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool) {
        log.append("\(reveal ? "reveal" : "preview") \(path) in \(session)")
    }

    func open(_ kind: PaletteOpenKind, region: LayoutRegion?, in session: SessionID, on host: HostRef) {
        log.append("open-kind \(kind.rawValue) \(region?.rawValue ?? "auto") \(session) \(host.rawValue)")
    }

    /// What `openPanel` answers (a refusal's text, or nil).
    var panelRefusal: String?
    private(set) var openedProps: [[String: JSONValue]?] = []
    func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in session: SessionID, on host: HostRef) async -> String? {
        log.append("open-panel \(panel) \(region?.rawValue ?? "auto") \(session) \(host.rawValue)")
        openedProps.append(props)
        return panelRefusal
    }

    func showError(_ message: String) { log.append("error \(message)") }
}

extension PaletteItem {
    func action(_ id: String) -> PaletteAction? { actions.first { $0.id == id } }

    /// Runs the action's `.run` closure, or builds its `.pushPage` page (false: no such action, or neither).
    @MainActor @discardableResult func run(_ id: String) -> Bool {
        switch action(id)?.effect {
        case .run(let perform)?: perform()
        case .pushPage(let make)?: _ = make()
        default: return false
        }
        return true
    }

    /// The page the action pushes.
    func pushed(_ id: String) -> PalettePage? {
        guard case .push(let page)? = action(id)?.effect else { return nil }
        return page
    }
}

extension PalettePage {
    var items: [PaletteItem] {
        guard case .list(let items) = content else { return [] }
        return items
    }
}
