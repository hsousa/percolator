import Foundation
import PercolatorProtocol

/// Percolator's own state a panel may read (#1479): a name in `panel.json`'s `context` adds its field to stdin's
/// `context` and reruns the tab on the matching session event. Read-only: a panel still acts only through click verbs.
enum PanelContextField: String, Sendable, CaseIterable {
    /// `context.sessions`: the project's sessions that aren't archived.
    case sessions
    /// `context.tabs`: the current session's open tabs.
    case tabs
    /// `context.workItems`: the host's live sessions on an issue, in every project (#1649).
    case workItems

    /// The refresh event a panel reading this field reruns on.
    var event: PanelRefreshSpec.Event {
        switch self {
        case .sessions: .sessions
        case .tabs: .tabs
        case .workItems: .workItems
        }
    }
}

/// How the `context` fields are drawn from the store, kept small: stdin stays bounded however many sessions or tabs.
enum PanelContextState {
    /// At most this many sessions (the most recently active); past it `sessionsTruncated` is true.
    static let maxSessions = 200
    /// At most this many tabs; past it `tabsTruncated` is true.
    static let maxTabs = 100
    /// At most this many sessions on an issue (the most recently active); past it `workItemsTruncated` is true.
    static let maxWorkItems = 200

    /// The non-archived `sessions` but the project's workspace (no session list shows it, ADR 0067), most recently active first (ties by id), at most `maxSessions`.
    static func sessions(_ sessions: [Session], current: SessionID?, in project: Project) -> (entries: [JSONValue], truncated: Bool) {
        let live = sessions.filter { isListed($0, in: project) }.sorted {
            $0.lastActivityAt == $1.lastActivityAt ? $0.id.description < $1.id.description : $0.lastActivityAt > $1.lastActivityAt
        }
        let entries = live.prefix(maxSessions).map { session in
            var entry = digest(session, in: project)
            entry["current"] = .bool(session.id == current)
            entry["lastActivity"] = .string(session.lastActivityAt.ISO8601Format())
            return JSONValue.object(entry)
        }
        return (entries, live.count > maxSessions)
    }

    static func isListed(_ session: Session, in project: Project) -> Bool {
        session.status != .archived && session.id != project.workspaceSessionID
    }

    /// What of a session a `sessions` panel reruns on: everything it is given but `current` and `lastActivity` (which
    /// moves with every agent event, and would rerun such panels all the time).
    static func digest(_ session: Session, in project: Project) -> [String: JSONValue] {
        var entry: [String: JSONValue] = [
            "id": .string(session.id.description),
            "name": .string(session.name),
            "status": .string(session.status.rawValue),
            "path": .string(session.workspace(in: project).path),
            "agents": .array(session.agents.map { agent in
                .object([
                    "id": .string(agent.id.description),
                    "provider": .string((agent.provider ?? .claude).rawValue),
                    "status": .string(agent.turn?.rawValue ?? "idle"),
                ])
            }),
        ]
        if let branch = PanelService.branch(of: session) { entry["branch"] = .string(branch) }
        return entry
    }

    /// The `workItems` of `sessions` (`Sequence.onWorkItems`: the first entry with an issue is the session to show), at most
    /// `maxWorkItems`.
    static func workItems(_ sessions: some Sequence<Session>) -> (entries: [JSONValue], truncated: Bool) {
        let live = sessions.onWorkItems
        return (live.prefix(maxWorkItems).compactMap(workItem), live.count > maxWorkItems)
    }

    /// A session's `workItems` entry; nil without an issue or archived. Other projects' sessions are among them: nothing else
    /// of the session goes in.
    static func workItem(_ session: Session) -> JSONValue? {
        guard session.status != .archived, let item = session.workItem else { return nil }
        return .object([
            "session": .string(session.id.description), "tracker": .string(item.tracker.rawValue), "reference": .string(item.reference),
            "url": .string(item.url),
        ])
    }

    /// The session's tabs in its layout, region by region (main, bottom, side) in their order, at most `maxTabs`. Which
    /// tab is selected is each client's own (`ClientSceneState`), so it isn't here.
    static func tabs(of session: Session) -> (entries: [JSONValue], truncated: Bool) {
        let layout = session.effectiveLayout
        let all = LayoutRegion.allCases.flatMap { region in layout.surfaces(in: region).map { (region, $0) } }
        let entries = all.prefix(maxTabs).map { region, surface in
            var entry: [String: JSONValue] = ["id": .string(surface.id), "kind": .string(kind(of: surface)), "region": .string(region.rawValue)]
            if let title = title(of: surface, in: session) { entry["title"] = .string(title) }
            return JSONValue.object(entry)
        }
        return (entries, all.count > maxTabs)
    }

    private static func kind(of surface: Surface) -> String {
        switch surface {
        case .agent: "agent"
        case .diff: "diff"
        case .files: "files"
        case .settings: "settings"
        case .terminal: "terminal"
        case .tasks: "tasks"
        case .browser: "browser"
        case .simulator: "simulator"
        case .preview: "preview"
        case .panel: "panel"
        case .unknown(let kind, _, _): kind
        }
    }

    /// A terminal's name, a browser tab's page title (else its URL), a preview's path, a panel tab's panel.
    private static func title(of surface: Surface, in session: Session) -> String? {
        switch surface {
        case .terminal(let id): session.terminals.first { $0.id == id }?.name
        case .browser(let id):
            session.browserTabs?.first { $0.id == id }.flatMap { tab in tab.title.flatMap { $0.isEmpty ? nil : $0 } ?? (tab.url.isEmpty ? nil : tab.url) }
        case .preview(let id): session.previewTabs?.first { $0.id == id }?.path
        case .panel(let id): session.panelTabs?.first { $0.id == id }?.panel
        default: nil
        }
    }
}

/// What a tab's last run was given of the project's sessions (#1479), to tell its `sessions` event. Per tab: another tab
/// running meanwhile says nothing about what this one shows.
struct PanelSessionsGiven: Sendable {
    private var project: Project?
    private var digests: [SessionID: [String: JSONValue]] = [:]

    /// A run is about to read the sessions: until `record`, every change counts (the read may have missed it).
    mutating func reset() { self = PanelSessionsGiven() }

    mutating func record(_ sessions: [Session], in project: Project) {
        self.project = project
        digests = [:]
        for session in sessions where PanelContextState.isListed(session, in: project) { digests[session.id] = PanelContextState.digest(session, in: project) }
    }

    /// Notes that session `id` is now `session` (nil or archived: gone from the list); whether that differs from before.
    mutating func changed(_ id: SessionID, to session: Session?) -> Bool {
        guard let project else { return true }
        let digest = session.flatMap { PanelContextState.isListed($0, in: project) ? PanelContextState.digest($0, in: project) : nil }
        guard digests[id] != digest else { return false }
        digests[id] = digest
        return true
    }
}

/// What a tab's last run was given of the host's sessions on an issue (#1649), to tell its `workItems` event, as
/// `PanelSessionsGiven` does for `sessions`. An entry alone counts: which session is the most recently active doesn't.
struct PanelWorkItemsGiven: Sendable {
    private var entries: [SessionID: (project: ProjectID, entry: JSONValue)]?

    /// A run is about to read them: until `record`, every change counts.
    mutating func reset() { entries = nil }

    mutating func record(_ sessions: [Session]) {
        entries = [:]
        for session in sessions { entries?[session.id] = PanelContextState.workItem(session).map { (session.projectID, $0) } }
    }

    /// Notes that session `id` is now `session` (nil: gone); whether its entry differs from before.
    mutating func changed(_ id: SessionID, to session: Session?) -> Bool {
        guard let entries else { return true }
        let entry = session.flatMap(PanelContextState.workItem)
        guard entries[id]?.entry != entry else { return false }
        self.entries?[id] = session.flatMap { session in entry.map { (session.projectID, $0) } }
        return true
    }

    /// The project is gone, with its sessions; whether any was given.
    mutating func removed(_ project: ProjectID) -> Bool {
        guard let entries else { return true }
        let kept = entries.filter { $0.value.project != project }
        self.entries = kept
        return kept.count != entries.count
    }
}
