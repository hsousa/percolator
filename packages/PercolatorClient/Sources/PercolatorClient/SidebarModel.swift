import Foundation
import PercolatorProtocol

/// What the sidebar shows, derived from the store: projects with their sessions, ordered and badged. Pure, so the
/// ordering, filtering and badge rules are tested without a UI. The host level is omitted while there is one host.
public struct SidebarModel: Equatable, Sendable {
    public enum Badge: Equatable, Sendable { case none, running, waiting, limited, stopped, missing, unread }
    public enum Kind: Equatable, Sendable { case root, worktree }

    /// The state glyph a row shows: the badge refined by session status (creating) and the kind of pending request.
    public enum GlyphState: Equatable, Sendable, CaseIterable {
        case idle, working, waitingApproval, waitingQuestion, unread, limited, stopped, missing, creating
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let id: SessionID
        public let name: String
        public let kind: Kind
        public let badge: Badge
        /// Another live session of the same project uses this session's folder.
        public let sharedWorkspace: Bool
        /// Tasks the session's agents are running.
        public let runningTasks: Int
        public let glyph: GlyphState
        /// When the running turn started (earliest across the session's agents); nil when none runs.
        public let turnStartedAt: Date?
        /// The session's first pending approval or question (`Session.firstPendingRequest`), with that agent's id in
        /// `pendingAgentID`.
        public let pending: PendingRequestSummary?
        public let pendingAgentID: AgentID?
        public let git: GitSummary?
        /// The session has an agent that has been used (`SidebarModel.hasUsedAgent`). Every session gets an agent when
        /// it is made, so a project's home that was never prompted has one too: that one doesn't count.
        public let hasAgent: Bool
        fileprivate let lastActivityAt: Date

        /// The session has a used agent (`hasAgent`) and is not missing.
        public var isAlive: Bool { hasAgent && glyph != .missing }

        /// The activity time only orders rows, and the order is the rows' position: two models with the same rows in
        /// the same places show the same sidebar, so `DaemonStore` doesn't wake the sidebar for a bare activity change.
        public static func == (lhs: Row, rhs: Row) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.kind == rhs.kind && lhs.badge == rhs.badge
                && lhs.sharedWorkspace == rhs.sharedWorkspace
                && lhs.runningTasks == rhs.runningTasks && lhs.glyph == rhs.glyph && lhs.turnStartedAt == rhs.turnStartedAt
                && lhs.pending == rhs.pending && lhs.pendingAgentID == rhs.pendingAgentID && lhs.git == rhs.git && lhs.hasAgent == rhs.hasAgent
        }
    }

    /// A ⌘1–9 target: just what the menu needs, so a window can keep it without following every session change.
    public struct QuickSwitchItem: Equatable, Sendable {
        public let id: SessionID
        public let name: String

        public init(id: SessionID, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct ProjectSection: Identifiable, Equatable, Sendable {
        public let id: ProjectID
        public let name: String
        /// The project's home session (`Project.homeSessionID`) when it names a live session of the project; it is not in `rows`.
        public let home: Row?
        /// The project's live sessions; archived ones are listed only by the project's Home tab (`HomeModel`).
        public let rows: [Row]
        /// The parent folder (home shown as `~`), on the first section of each run of projects with the same parent
        /// folder; nil elsewhere and when the sidebar is not grouped.
        public let groupHeader: String?
        /// The unabbreviated parent folder behind `groupHeader`; non-nil exactly when `groupHeader` is.
        public let groupParentPath: String?
        /// The section's group is collapsed: its projects are not listed (the group's header stays), and its sessions are
        /// not quick-switch targets. Never set when the sidebar is not grouped or a filter is active.
        public let isCollapsed: Bool

        /// The header row's selection tag: the home's id, else an id no session has (its local part is not a UUID), so
        /// the header always carries a plain `SessionID` tag. A `List(selection: Binding<SessionID?>)` matches only
        /// `SessionID` tags; an `Optional` one (`home?.id`) never selects. Without a home the row is selection-disabled.
        public var headerTag: SessionID {
            home?.id ?? SessionID(host: id.host, local: "project-header/\(id.local)")
        }

        /// The home (first) and the rows whose badge is `badge`: what an attention list (the menu bar) shows.
        public func rows(with badge: Badge) -> [Row] {
            ([home].compactMap { $0 } + rows).filter { $0.badge == badge }
        }

        /// "<project> · <session>" for an attention list; the home (named after the project) reads "<project> · Home".
        public func attentionLabel(for row: Row) -> String {
            let parts = attentionParts(for: row)
            return "\(parts.project) · \(parts.session)"
        }

        /// The two halves of `attentionLabel`: the project and the session part ("Home" for the home).
        public func attentionParts(for row: Row) -> (project: String, session: String) {
            (name, row.id == home?.id ? String(localized: "Home") : row.name)
        }
    }

    public let sections: [ProjectSection]
    public let runningCount: Int
    public let waitingCount: Int
    /// Up to nine live sessions in the order the sidebar shows them (project order, then row order; the filter applies; collapsed groups are skipped), for ⌘1–9.
    public let quickSwitch: [QuickSwitchItem]
    public var quickSwitchOrder: [SessionID] { quickSwitch.map(\.id) }

    public init(
        projects: [Project], sessions: [Session], filter: String = "", groupByParent: Bool = false,
        collapsedGroups: Set<String> = [], home: String = NSHomeDirectory(), now: Date = Date()
    ) {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [ProjectSection] = []
        var previousParent: String?
        for project in projects {
            let live = sessions.filter { $0.projectID == project.id && $0.status != .archived }
            var rows = live.map { Row(session: $0, shared: Self.isShared($0, among: live), now: now) }
            var homeRow: Row?
            if let homeID = project.homeSessionID, let index = rows.firstIndex(where: { $0.id == homeID }) {
                homeRow = rows.remove(at: index)
            }
            if !query.isEmpty {
                let projectMatches = project.name.localizedStandardContains(query)
                rows = rows.filter { projectMatches || $0.name.localizedStandardContains(query) }
                if let candidate = homeRow, !projectMatches, !candidate.name.localizedStandardContains(query) { homeRow = nil }
                if rows.isEmpty && homeRow == nil { continue }
            }
            rows.sort(by: Self.isOrderedBefore)
            let parent = project.parentPath
            let startsRun = groupByParent && parent != previousParent
            let header = startsRun ? Self.abbreviated(parent, home: home) : nil
            previousParent = parent
            let collapsed = groupByParent && query.isEmpty && collapsedGroups.contains(parent)
            sections.append(ProjectSection(
                id: project.id, name: project.name, home: homeRow, rows: rows, groupHeader: header,
                groupParentPath: startsRun ? parent : nil, isCollapsed: collapsed
            ))
        }
        self.sections = sections
        let counts = AttentionCounts(sessions: sessions)
        runningCount = counts.running
        waitingCount = counts.waiting
        quickSwitch = sections
            .filter { !$0.isCollapsed }
            .flatMap { [$0.home].compactMap { $0 } + $0.rows }
            .prefix(9)
            .map { QuickSwitchItem(id: $0.id, name: $0.name) }
    }

    /// An idle session whose limit is in force at `now` is `.limited` (a wait, shown above unread); every other status wins over it.
    public static func badge(for status: SessionStatus, unread: Bool = false, limit: AgentLimit? = nil, now: Date = Date()) -> Badge {
        switch status {
        case .running, .creating: .running
        case .waiting: .waiting
        case .stopped: .stopped
        case .missing: .missing
        case .idle: limit?.isActive(at: now) == true ? .limited : unread ? .unread : .none
        case .archived: .none
        }
    }

    static func glyph(status: SessionStatus, badge: Badge, pending: PendingRequestSummary?) -> GlyphState {
        if status == .creating { return .creating }
        switch badge {
        case .waiting: return pending?.kind == .approval ? .waitingApproval : .waitingQuestion
        case .running: return .working
        case .limited: return .limited
        case .stopped: return .stopped
        case .missing: return .missing
        case .unread: return .unread
        case .none: return .idle
        }
    }

    /// `path` with the home directory shown as `~`; a path outside home stays absolute.
    static func abbreviated(_ path: String, home: String) -> String {
        var home = home
        while home.count > 1, home.hasSuffix("/") { home.removeLast() }
        guard home != "/", !home.isEmpty else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func workspaceKey(_ session: Session) -> String {
        switch session.workspace {
        case .root: "root"
        case .worktree(let path, _, _, _): path
        }
    }

    private static func isShared(_ session: Session, among live: [Session]) -> Bool {
        live.contains { $0.id != session.id && workspaceKey($0) == workspaceKey(session) }
    }

    /// Root before worktree, then most recent activity, then id for a stable order.
    private static func isOrderedBefore(_ lhs: Row, _ rhs: Row) -> Bool {
        if lhs.kind != rhs.kind { return lhs.kind == .root }
        if lhs.lastActivityAt != rhs.lastActivityAt { return lhs.lastActivityAt > rhs.lastActivityAt }
        return lhs.id.description < rhs.id.description
    }
}

extension SidebarModel {
    /// An agent of the session has been used: it has a conversation (now, or before a `/clear`), a turn in flight or a
    /// last exit, or runs in terminal mode, or the session is running, waiting or stopped. The agent `session.create`
    /// makes is unused until its first prompt, so a fresh home's header stays minimal.
    static func hasUsedAgent(_ session: Session) -> Bool {
        guard !session.agents.isEmpty else { return false }
        if [.running, .waiting, .stopped].contains(session.status) { return true }
        return session.agents.contains {
            $0.conversationID != nil || !$0.previousConversationIDs.isEmpty || $0.turn != nil || $0.lastExit != nil
                || $0.mode == .terminal
        }
    }
}

extension SidebarModel.Row {
    fileprivate init(session: Session, shared: Bool, now: Date) {
        id = session.id
        name = session.name
        badge = SidebarModel.badge(for: session.status, unread: session.unread, limit: session.activeLimit(at: now), now: now)
        runningTasks = session.runningTasks
        sharedWorkspace = shared
        lastActivityAt = session.lastActivityAt
        hasAgent = SidebarModel.hasUsedAgent(session)
        let first = session.firstPendingRequest
        pending = first?.request
        pendingAgentID = first?.agent
        git = session.git
        turnStartedAt = session.agents.compactMap(\.turnStartedAt).min()
        glyph = SidebarModel.glyph(status: session.status, badge: badge, pending: pending)
        switch session.workspace {
        case .root: kind = .root
        case .worktree: kind = .worktree
        }
    }
}
