import Foundation
import PercolatorProtocol

/// A sample sidebar for looking at the sidebar's design in the dev app (#894): projects and groups of every shape and
/// sessions in every state. Only a DEBUG `percolatord` with `PERCOLATOR_DEMO_SIDEBAR=1` seeds it (`Daemon.start`, after
/// the startup reconcile that would turn a stored running/waiting session into a stopped one); `scripts/demo-sidebar.sh`
/// starts one on a throwaway home. The sessions run nothing: their status, pending request, limit and task count are
/// stored as shown. Folders named are never created or touched.
enum DemoSidebarSeed {
    static let environmentKey = "PERCOLATOR_DEMO_SIDEBAR"

    static func isRequested(environment: [String: String], debug: Bool) -> Bool {
        debug && environment[environmentKey] == "1"
    }

    /// One session of the sample: its state, and how it runs.
    private struct Spec {
        var name: String
        var status: SessionStatus = .idle
        var unread = false
        var pending: PendingRequestSummary.Kind?
        var limited = false
        var tasks = 0
        var outcome: SessionOutcomeState?
        var worktree = false
        /// Another session of the project uses this one's folder.
        var folder: String?
        /// The id of the session that spawned this one (#704).
        var parent: String?
        var plan: SpawnPlan?
    }

    private struct ProjectSpec {
        var name: String
        var sessions: [Spec]
    }

    /// The demo parent's approved plan: 5 items, 3 spent by its seeded children.
    static let demoPlan = SpawnPlan(
        id: "demo-plan", summary: "Refactor the settings pane", mode: .parallel,
        items: (0..<5).map { index in
            SpawnPlanItem(id: "demo-item-\(index)", title: "Part \(index + 1)", purpose: "", childID: index < 3 ? SessionID(host: HostID(rawValue: "demo"), local: "demo-child-\(index)") : nil)
        },
        state: .approved, approvedBy: .person, requestedAt: Date(timeIntervalSince1970: 0)
    )

    private static let everyState: [Spec] = [
        Spec(name: "refactor the settings pane", status: .running, plan: DemoSidebarSeed.demoPlan),
        Spec(name: "approve the migration", status: .waiting, pending: .approval, worktree: true),
        Spec(name: "which database should it use?", status: .waiting, pending: .question),
        Spec(name: "fix flaky login test", unread: true, worktree: true),
        Spec(name: "wait for the usage limit", limited: true),
        Spec(name: "crashed halfway through", status: .stopped, worktree: true),
        Spec(name: "workspace deleted", status: .missing, worktree: true),
        Spec(name: "setting up the checkout", status: .creating, worktree: true),
        Spec(name: "dev server running in the background", tasks: 2),
        Spec(name: "migration shipped", outcome: .done, worktree: true),
        Spec(name: "needs the staging API key", outcome: .blocked),
        Spec(name: "tests still red after three tries", outcome: .failed),
        Spec(name: "ready for you to land", outcome: .handoff, worktree: true),
        Spec(name: "idle in a worktree", worktree: true),
        Spec(name: "idle in the project root"),
        // Children of "refactor the settings pane" (#704): a cross-project one is in "notes".
        Spec(name: "port the toggles", status: .running, parent: "demo-percolator-0"),
        Spec(name: "write the pane tests", status: .waiting, pending: .approval, parent: "demo-percolator-0"),
        Spec(name: "update the screenshots", outcome: .done, parent: "demo-percolator-0"),
        Spec(name: "check the accessibility labels", outcome: .blocked, parent: "demo-percolator-0"),
        Spec(name: "migrate the old defaults", outcome: .failed, parent: "demo-percolator-0"),
    ]

    private static let projects: [ProjectSpec] = [
        // Top level: one of every shape.
        ProjectSpec(name: "percolator", sessions: everyState),
        ProjectSpec(name: "scratchpad", sessions: []),
        ProjectSpec(name: "notes", sessions: [Spec(name: "which template should it use?", status: .waiting, pending: .question),
            Spec(name: "draft the release notes", status: .running, parent: "demo-percolator-0"),
        ]),
        ProjectSpec(name: "a-project-with-a-name-that-is-far-too-long-to-fit", sessions: [
            Spec(name: "a session title that keeps going and going until it has to be truncated somewhere", unread: true),
            Spec(name: "short"),
        ]),
        // Group "Work": quiet, attention and an empty member.
        ProjectSpec(name: "api", sessions: [
            Spec(name: "add pagination", status: .running), Spec(name: "review the schema", status: .waiting, pending: .approval),
            Spec(name: "shared folder A", worktree: true, folder: "shared"), Spec(name: "shared folder B", worktree: true, folder: "shared"),
        ]),
        ProjectSpec(name: "web", sessions: [Spec(name: "dark mode"), Spec(name: "old branch", status: .stopped)]),
        ProjectSpec(name: "infra", sessions: []),
        // Group "Side projects": blocked by a limit, one handed back to the person.
        ProjectSpec(name: "game", sessions: [Spec(name: "tune the physics", limited: true)]),
        ProjectSpec(name: "blog", sessions: [
            Spec(name: "draft a post", unread: true), Spec(name: "proofread the post", outcome: .handoff),
        ]),
    ]

    /// Which projects are in a group: names, in the order the sidebar shows them (top-level entries and groups interleave).
    private static let groups: [(name: String, projects: [String])] = [
        ("Work", ["api", "web", "infra"]),
        ("Side projects", ["game", "blog"]),
    ]

    /// Adds the sample to `store` (projects, sessions, groups); nothing if it is already there (a restart of the same home).
    static func apply(to store: StateStore, host: HostID, folder: String, now: Date = Date()) async throws {
        var created: [String: Project] = [:]
        var tick = 0.0
        for spec in projects {
            let id = ProjectID(host: host, local: "demo-\(spec.name)")
            let path = "\(folder)/\(spec.name)"
            let project = try await store.addProject(at: path) {
                Project(id: id, name: spec.name, path: path, isGitRepository: false, createdAt: now)
            }
            created[spec.name] = project
            for (index, session) in spec.sessions.enumerated() {
                let sessionID = SessionID(host: host, local: "demo-\(spec.name)-\(index)")
                guard await store.session(sessionID) == nil else { continue }
                tick += 1
                try await store.insert(makeSession(session, id: sessionID, project: project, path: path, now: now, order: tick))
            }
        }
        // Groups once: a second apply finds them (by name) and leaves the layout alone.
        let existing = await store.sidebar.entries.compactMap { entry -> String? in
            if case .group(let group) = entry { group.name } else { nil }
        }
        var ops: [SidebarOp] = []
        for group in groups where !existing.contains(group.name) {
            let ids = group.projects.compactMap { created[$0]?.id }
            ops.append(.createGroup(GroupID(host: host, local: "demo-group-\(group.name)"), name: group.name, index: .max, projectIDs: ids))
        }
        if !ops.isEmpty { try await store.applySidebar(ops) }
    }

    private static func makeSession(_ spec: Spec, id: SessionID, project: Project, path: String, now: Date, order: Double) -> Session {
        var agent = Agent(
            id: AgentID(host: id.host, local: "\(id.local)-agent"), conversationID: "demo-conversation", previousConversationIDs: [],
            turn: spec.status == .running ? .running : spec.status == .waiting ? .waiting : nil,
            runningTasks: spec.tasks > 0 ? spec.tasks : nil,
            turnStartedAt: spec.status == .running ? now.addingTimeInterval(-95) : nil
        )
        if let kind = spec.pending {
            agent.pendingRequest = PendingRequestSummary(
                requestID: "demo-\(id.local)", kind: kind, tool: kind == .approval ? "Bash" : "AskUserQuestion",
                detail: kind == .approval ? "swift test --filter Sidebar" : nil
            )
        }
        if spec.limited { agent.limit = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(3 * 3600)) }
        let workspace: Workspace = spec.worktree
            ? .worktree(path: "\(path)/\(spec.folder ?? id.local)", branch: "demo/\(id.local)", baseRef: "main", owned: true)
            : .root
        let created = now.addingTimeInterval(-86_400 + order)
        return Session(
            id: id, projectID: project.id, name: spec.name, workspace: workspace, status: spec.status, agents: [agent],
            createdAt: created, lastActivityAt: now.addingTimeInterval(-order * 60), unread: spec.unread,
            outcome: spec.outcome.map { SessionOutcome(state: $0, summary: Self.summary(of: $0), at: now) },
            parentID: spec.parent.map { SessionID(host: id.host, local: $0) }, plan: spec.plan
        )
    }

    private static func summary(of state: SessionOutcomeState) -> String {
        switch state {
        case .done: "Merged the migration and the tests pass"
        case .blocked: "Needs the staging API key to continue"
        case .failed: "Gave up after three attempts at the flaky test"
        case .handoff: "Ready for review: run /ptr:done to land it"
        }
    }
}
