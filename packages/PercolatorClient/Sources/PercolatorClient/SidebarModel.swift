import Foundation
import PercolatorProtocol

/// What the sidebar shows, derived from the store: groups and projects with their sessions, in the host's sidebar layout
/// order (`SidebarLayout.effective`), badged. Pure, so the ordering, grouping and badge rules are tested without a UI.
/// The host level is omitted while there is one host.
public struct SidebarModel: Equatable, Sendable {
    public enum Badge: Equatable, Sendable { case none, running, waiting, limited, stopped, missing, unread }
    public enum Kind: Equatable, Sendable { case root, worktree }

    /// The state glyph a row shows: the badge refined by session status (creating), the kind of pending request and, for
    /// an idle session with nothing to read, its running tasks (`background`, #747).
    public enum GlyphState: Equatable, Sendable, CaseIterable {
        case idle, working, waitingApproval, waitingQuestion, unread, limited, stopped, missing, creating, background
        /// The session's build/test job runs or waits in the machine-wide queue (#924). Never produced here: the UI
        /// derives them from the row's slot (`SidebarRowContent.displayGlyph`).
        case building, queued
        /// The session's work waits in the project's merge queue or is being landed (#1592). As above: the UI derives them
        /// (`SidebarRowContent.landing`).
        case mergeQueued, merging
        /// An agent reported its outcome and rests (#698, `session_report`); `handoff`
        /// (#1120): its part is finished and the person acts next.
        case done, blocked, failed, handoff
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
        /// What the session's agents reported (`Session.outcome`, #698); an agent's next turn clears its own.
        public let outcome: SessionOutcome?
        /// When the running turn started (earliest across the session's agents); nil when none runs.
        public let turnStartedAt: Date?
        /// The session's first pending approval or question (`Session.firstPendingRequest`), with that agent's id in
        /// `pendingAgentID`.
        public let pending: PendingRequestSummary?
        public let pendingAgentID: AgentID?
        /// The session's work waits for the person to approve landing it (`DaemonStore.landingApprovals`, #1604).
        public let awaitsLandingApproval: Bool
        public let git: GitSummary?
        /// The session has an agent that has been used (`SidebarModel.hasUsedAgent`). Every session gets an agent when
        /// it is made, so one never prompted has one too: that one doesn't count.
        public let hasAgent: Bool
        /// The session that spawned this one (`Session.parentID`, #704), as stored: it may be archived or gone.
        public let parentID: SessionID?
        /// The sessions this session's agent planned to start (`Session.plan`, #1069); shown in its row menu.
        public let plan: SpawnPlan?
        /// The live parent's name (nested or not): the detach item and the cross-project marker read it.
        public fileprivate(set) var parentName: String?
        /// The row sits one step in under its parent (`parentID`): the parent is live in the same project and is itself a
        /// top-level row (depth 1, ADR 0012).
        public fileprivate(set) var isNested = false
        /// The parent when it lives in another project: the row is top-level in its own project with a ↗ marker.
        public fileprivate(set) var crossProjectParent: CrossProjectParent?
        /// Count and worst state of the nested children; nil without any.
        public fileprivate(set) var children: Rollup?
        /// The window collapsed this parent's children (`ClientSceneState.collapsedParentIDs`); only set with `children`.
        public fileprivate(set) var childrenCollapsed = false
        /// The session's activity time while the layout sorts sessions by `recentActivity`, else nil.
        fileprivate let orderingActivity: Date?

        /// Something of it waits for the person's answer: a request of an agent's, or the merge queue's approval.
        public var needsInput: Bool { pending != nil || awaitsLandingApproval }

        /// The session has a used agent (`hasAgent`) and is not missing.
        public var isAlive: Bool { hasAgent && glyph != .missing }

        /// The activity time is not shown: in manual order it is ignored, so `DaemonStore` doesn't wake the sidebar for a
        /// bare activity change. Under `recentActivity` it orders the rows, so it takes part (`orderingActivity`) and an
        /// activity tick wakes the sidebar, which re-sorts (the daemon publishes no `sidebar` event for it).
        public static func == (lhs: Row, rhs: Row) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.kind == rhs.kind && lhs.badge == rhs.badge
                && lhs.orderingActivity == rhs.orderingActivity
                && lhs.sharedWorkspace == rhs.sharedWorkspace
                && lhs.runningTasks == rhs.runningTasks && lhs.glyph == rhs.glyph
                && lhs.outcome == rhs.outcome && lhs.turnStartedAt == rhs.turnStartedAt
                && lhs.pending == rhs.pending && lhs.pendingAgentID == rhs.pendingAgentID && lhs.git == rhs.git && lhs.hasAgent == rhs.hasAgent
                && lhs.parentID == rhs.parentID && lhs.plan == rhs.plan && lhs.parentName == rhs.parentName
                && lhs.isNested == rhs.isNested && lhs.crossProjectParent == rhs.crossProjectParent
                && lhs.children == rhs.children && lhs.childrenCollapsed == rhs.childrenCollapsed
                && lhs.awaitsLandingApproval == rhs.awaitsLandingApproval
        }
    }

    /// The live parent of a row in another project: what the row's ↗ marker opens and says about it.
    public struct CrossProjectParent: Equatable, Sendable {
        public let id: SessionID
        public let name: String
        public let projectName: String?
        public let glyph: GlyphState
        public let outcome: SessionOutcome?

        public init(id: SessionID, name: String, projectName: String? = nil, glyph: GlyphState = .idle, outcome: SessionOutcome? = nil) {
            self.id = id
            self.name = name
            self.projectName = projectName
            self.glyph = glyph
            self.outcome = outcome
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
        /// The project's live sessions; archived ones are listed by the project page (`ProjectPageModel`).
        public let rows: [Row]
        /// The project's workspace (ADR 0067), never one of `rows`: its state shows on the project's own line. Nil on
        /// an older daemon, or when it couldn't be made.
        public let workspace: Row?
        /// The section's group, nil for a top-level project.
        public let group: GroupRef?
        /// The window collapsed the project (#894): its header shows the rollup, the UI lists no session rows. `rows` keep
        /// every live session, so the rollup and an attention list still see them.
        public let isCollapsed: Bool

        init(id: ProjectID, name: String, rows: [Row], workspace: Row? = nil, group: GroupRef?, isCollapsed: Bool = false) {
            self.id = id
            self.name = name
            self.rows = rows
            self.workspace = workspace
            self.group = group
            self.isCollapsed = isCollapsed
        }

        /// The project's count and worst state (`Rollup`): the collapsed header's badge.
        public var rollup: Rollup { Rollup(rows: rows) }

        /// The rows the UI lists: `rows` without the children of a collapsed parent (#704). A collapsed project is the
        /// UI's own call (`isCollapsed`).
        public var visibleRows: [Row] {
            let collapsed = Set(rows.filter(\.childrenCollapsed).map(\.id))
            return rows.filter { !($0.isNested && $0.parentID.map(collapsed.contains) == true) }
        }

        /// A session's tree line (#894, #704): another sibling follows it, the trunk running on past it. A top-level row's
        /// siblings are the top-level rows below it (its children don't count); a child's, the children of its parent.
        public func hasSiblingBelow(_ row: Row) -> Bool {
            guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return false }
            let below = rows[(index + 1)...]
            return row.isNested ? below.contains { $0.isNested && $0.parentID == row.parentID } : below.contains { !$0.isNested }
        }

        /// Where a dragged child is dropped, relative to a row of the section.
        public enum DropPlacement: Equatable, Sendable {
            case before(SessionID), after(SessionID), end
        }

        /// A drag of nested `child` ends in a detach unless the drop is inside its run (#704): next to a sibling or right
        /// below its parent only reorders. Above the parent, among other rows or at the end detaches. A row that isn't a
        /// nested child here never detaches.
        public func dropDetaches(child: SessionID, at placement: DropPlacement) -> Bool {
            guard let row = rows.first(where: { $0.id == child }), row.isNested, let parent = row.parentID else { return false }
            func isSibling(_ id: SessionID) -> Bool { rows.contains { $0.id == id && $0.isNested && $0.parentID == parent } }
            switch placement {
            case .before(let target): return !isSibling(target)
            case .after(let target): return !(target == parent || isSibling(target))
            case .end: return true
            }
        }

        /// The row a menu-detached child lands before: the first row after its parent's run; nil = the end of the section.
        public func detachDestination(of child: SessionID) -> SessionID? {
            guard let row = rows.first(where: { $0.id == child }), row.isNested, let parent = row.parentID,
                  let start = rows.firstIndex(where: { $0.id == parent }) else { return nil }
            return rows[(start + 1)...].first { !($0.isNested && $0.parentID == parent) }?.id
        }

        /// The row is the project's last: its elbow is the rounded └.
        public func isLast(_ row: Row) -> Bool { !hasSiblingBelow(row) }

        /// The rows whose badge is `badge`: what an attention list (the menu bar) shows. The workspace is one of them while
        /// it waits on the person, as `waitingCount` has it.
        public func rows(with badge: Badge) -> [Row] {
            (badge == .waiting ? [workspace].compactMap(\.self) : []).filter { $0.badge == badge } + rows.filter { $0.badge == badge }
        }

        /// "<project> · <session>" for an attention list; the project alone for its workspace.
        public func attentionLabel(for row: Row) -> String {
            let parts = attentionParts(for: row)
            return parts.session.map { "\(parts.project) · \($0)" } ?? parts.project
        }

        /// The two halves of `attentionLabel`: the project and the session (nil for the workspace).
        public func attentionParts(for row: Row) -> (project: String, session: String?) {
            (name, row.id == workspace?.id ? nil : row.name)
        }
    }

    /// A project's live sessions in one line (#894): how many, how many need the person, and the worst state. Pure, shared
    /// with the hierarchy's parent rollup (#704).
    public struct Rollup: Equatable, Sendable {
        /// Worst first: this order is the precedence.
        public enum Worst: Int, Equatable, Sendable, CaseIterable {
            case needsApproval, question, failed, blocked
            /// The agent handed the next step to the person (#1120): it waits on them, after everything else.
            case handoff
        }

        public let count: Int
        /// Sessions in any `Worst` state.
        public let needYou: Int
        public let worst: Worst?

        public init(count: Int, needYou: Int, worst: Worst?) {
            self.count = count
            self.needYou = needYou
            self.worst = worst
        }

        init(rows: [Row]) {
            let states = rows.compactMap { Self.state(of: $0.glyph) }
            self.init(count: rows.count, needYou: states.count, worst: states.min { $0.rawValue < $1.rawValue })
        }

        /// A stopped or missing session is `failed`; one held by a limit is `blocked`.
        static func state(of glyph: GlyphState) -> Worst? {
            switch glyph {
            case .waitingApproval: .needsApproval
            case .waitingQuestion: .question
            case .stopped, .missing, .failed: .failed
            case .limited, .blocked: .blocked
            case .handoff: .handoff
            case .idle, .working, .unread, .creating, .background, .building, .queued, .mergeQueued, .merging, .done: nil
            }
        }

        /// "7", "7 · 2 need you", "7 · 1 needs you"; nil for an empty project. The collapsed header shows only the count
        /// and a dot: this wording is its tooltip and accessibility label.
        public var label: String? {
            guard count > 0 else { return nil }
            guard needYou > 0 else { return "\(count)" }
            return needYou == 1
                ? String(localized: "\(count) · \(needYou) needs you")
                : String(localized: "\(count) · \(needYou) need you")
        }
    }

    /// Where a project section sits: its group and how that group shows.
    public struct GroupRef: Equatable, Sendable {
        public let id: GroupID
        public let name: String
        /// The section is the group's first project.
        public let isFirstInGroup: Bool
        public let isCollapsed: Bool
        public let projectCount: Int
    }

    /// A group's header row. Shown for every group, an empty one included.
    public struct GroupHeader: Identifiable, Equatable, Sendable {
        public let id: GroupID
        public let name: String
        public let projectCount: Int
        public let isCollapsed: Bool
        /// Live sessions of the group's projects (their workspaces too) holding something for the person to answer (`Row.needsInput`).
        /// Always computed; the UI shows it only while the group is collapsed.
        public let attentionCount: Int
    }

    /// One sidebar entry in display order: a group header, or a project shown (a collapsed group's projects are not).
    public enum Item: Identifiable, Equatable, Sendable {
        case group(GroupHeader)
        case project(ProjectSection)

        public enum ItemID: Hashable, Sendable {
            case group(GroupID)
            case project(ProjectID)
        }

        public var id: ItemID {
            switch self {
            case .group(let header): .group(header.id)
            case .project(let section): .project(section.id)
            }
        }
    }

    /// Group headers and shown projects, in display order.
    public let items: [Item]
    /// The shown projects in display order (collapsed groups' projects excluded).
    public let sections: [ProjectSection]
    public let runningCount: Int
    public let waitingCount: Int
    /// Every live session in the order the sidebar shows them (section order, then row order; collapsed groups,
    /// projects and parents are skipped): what ⇧⌘[ / ⇧⌘] walk.
    public let sessionOrder: [QuickSwitchItem]
    /// The first nine of `sessionOrder`, for ⌘1–9.
    public var quickSwitch: [QuickSwitchItem] { Array(sessionOrder.prefix(9)) }
    public var quickSwitchOrder: [SessionID] { quickSwitch.map(\.id) }

    /// `layout` is the host's (the mirror's `sidebar`): its effective form gives the project order, the groups and each
    /// project's session order; projects it lacks are appended (`SidebarLayout.effective`). Archived sessions are not listed,
    /// except those in `keeping`: a window's own archive keeps its row in place until the row's fade starts.
    /// `landingApprovals`: the sessions the merge queue holds for the person's approval (`DaemonStore.landingApprovals`).
    /// `space` (`ClientSceneState.shownSpace(in:)`) lists only that space, `sessionOrder` included; the counts stay the
    /// host's. Nil lists every one.
    public init(
        projects: [Project], sessions: [Session], layout: SidebarLayout = .empty, collapsedGroups: Set<GroupID> = [],
        collapsedProjects: Set<ProjectID> = [], collapsedParents: Set<SessionID> = [], keeping: Set<SessionID> = [],
        landingApprovals: Set<SessionID> = [], space: SpaceID? = nil, now: Date = Date()
    ) {
        let effective = layout.effective(projects: projects, sessions: sessions)
        let byActivity = effective.sessionSort == .recentActivity
        let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let workspaces = Set(projects.compactMap(\.workspaceSessionID))
        let live = sessions.filter { ($0.status != .archived || keeping.contains($0.id)) && !workspaces.contains($0.id) }
        let workspaceSessions = Dictionary(
            sessions.lazy.filter { workspaces.contains($0.id) && $0.status != .archived }.map { ($0.projectID, $0) }, uniquingKeysWith: { first, _ in first })
        let liveByProject = Dictionary(grouping: live, by: \.projectID)
        let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let workspaceNames = Dictionary(uniqueKeysWithValues: workspaceSessions.values.map { ($0.id, $0.name) })

        func section(_ id: ProjectID, group: GroupRef?) -> ProjectSection? {
            guard let project = projectsByID[id] else { return nil }
            let inProject = liveByProject[id] ?? []
            let inProjectByID = Dictionary(inProject.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Sessions per folder, counted once: a folder two or more live sessions use is shared.
            let perFolder = Dictionary(inProjectByID.values.map { (Self.workspaceKey($0), 1) }, uniquingKeysWith: +)
            func row(_ session: Session) -> Row {
                Row(
                    session: session, shared: perFolder[Self.workspaceKey(session), default: 0] > 1, byActivity: byActivity,
                    awaitsLandingApproval: landingApprovals.contains(session.id), now: now)
            }
            let ordered = (effective.sessionOrder[id] ?? []).compactMap { inProjectByID[$0] }.map(row)
            let rows = Self.nested(ordered, project: id, live: liveByID, workspaces: workspaceNames, collapsedParents: collapsedParents) { parent in
                CrossProjectParent(
                    id: parent.id, name: parent.name, projectName: projectsByID[parent.projectID]?.name,
                    glyph: Self.glyph(of: parent, awaitsLandingApproval: landingApprovals.contains(parent.id), now: now),
                    outcome: parent.outcome
                )
            }
            return ProjectSection(
                id: id, name: project.name, rows: rows, workspace: workspaceSessions[id].map(row), group: group, isCollapsed: collapsedProjects.contains(id)
            )
        }

        var items: [Item] = []
        for entry in space.map(effective.entries(in:)) ?? effective.entries {
            switch entry {
            case .project(let id):
                if let section = section(id, group: nil) { items.append(.project(section)) }
            case .group(let group):
                let collapsed = collapsedGroups.contains(group.id)
                let members = group.projectIDs.enumerated().compactMap { offset, id in
                    section(id, group: GroupRef(
                        id: group.id, name: group.name, isFirstInGroup: offset == 0, isCollapsed: collapsed,
                        projectCount: group.projectIDs.count
                    ))
                }
                let attention = members.reduce(0) { total, section in
                    total + section.rows.count { $0.needsInput } + (section.workspace?.needsInput == true ? 1 : 0)
                }
                items.append(.group(GroupHeader(
                    id: group.id, name: group.name, projectCount: members.count, isCollapsed: collapsed, attentionCount: attention
                )))
                if !collapsed { items += members.map(Item.project) }
            }
        }
        self.items = items
        sections = items.compactMap { if case .project(let section) = $0 { section } else { nil } }
        let counts = AttentionCounts(sessions: sessions, workspaces: workspaces)
        runningCount = counts.running
        waitingCount = counts.waiting
        sessionOrder = sections
            .filter { !$0.isCollapsed }
            .flatMap(\.visibleRows)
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

    /// A session's glyph: its status, or, while that is idle, the most urgent of its agents' own (ADR 0056).
    static func glyph(of session: Session, now: Date) -> GlyphState {
        switch session.status {
        case .creating: .creating
        case .waiting: waiting(on: session.firstPendingRequest?.request)
        case .running: .working
        case .stopped: .stopped
        case .missing: .missing
        case .archived: .idle
        case .idle: session.agents.map { restingGlyph(of: $0, now: now) }.max { urgency($0) < urgency($1) } ?? .idle
        }
    }

    /// The merge queue's question goes before everything but another question, and a session that isn't there.
    fileprivate static func glyph(of session: Session, awaitsLandingApproval: Bool, now: Date) -> GlyphState {
        let own = glyph(of: session, now: now)
        guard awaitsLandingApproval else { return own }
        return switch session.status {
        case .creating, .waiting, .missing, .archived: own
        case .running, .stopped, .idle: .waitingApproval
        }
    }

    /// One agent's glyph, whatever its neighbours do: its tab's icon.
    public static func glyph(of agent: Agent, now: Date = Date()) -> GlyphState {
        switch agent.turn {
        case .waiting: waiting(on: agent.pendingRequest)
        case .running: .working
        case nil: agent.lastExit != nil ? .stopped : restingGlyph(of: agent, now: now)
        }
    }

    private static func waiting(on request: PendingRequestSummary?) -> GlyphState {
        request?.kind == .approval ? .waitingApproval : .waitingQuestion
    }

    /// Between turns: a limit in force, then its report (#698), which stands for its unread turn, then unread, then the tasks
    /// it still runs (#747: the turn that started them is over and its `unread` is held).
    private static func restingGlyph(of agent: Agent, now: Date) -> GlyphState {
        if agent.limit?.isActive(at: now) == true { return .limited }
        if let outcome = agent.outcome { return glyph(of: outcome.state) }
        if agent.unread { return .unread }
        return (agent.runningTasks ?? 0) > 0 ? .background : .idle
    }

    /// Which of several resting agents a row shows, highest first.
    private static func urgency(_ glyph: GlyphState) -> Int {
        switch glyph {
        case .limited: 6
        case .blocked, .failed: 5
        case .unread: 4
        case .handoff: 3
        case .done: 2
        case .background: 1
        default: 0
        }
    }

    private static func glyph(of state: SessionOutcomeState) -> GlyphState {
        switch state {
        case .done: .done
        case .blocked: .blocked
        case .failed: .failed
        case .handoff: .handoff
        }
    }

    /// `ordered` (a project's live rows in sidebar order) with each child moved under its parent (#704): the parent is
    /// live, in `project` and top-level itself. Children keep their relative order; a row without such a parent stays
    /// top-level (a cross-project child gets its marker; a workspace's child only the
    /// name Detach needs: `live` holds none, `workspaces` names them). Parents learn their children's rollup and collapse.
    static func nested(
        _ ordered: [Row], project: ProjectID, live: [SessionID: Session], workspaces: [SessionID: String] = [:], collapsedParents: Set<SessionID>,
        crossProjectParent: (Session) -> CrossProjectParent
    ) -> [Row] {
        func parent(of row: Row) -> Session? {
            guard let id = row.parentID, id != row.id else { return nil }
            return live[id]
        }
        var tops: [Row] = []
        var childrenByParent: [SessionID: [Row]] = [:]
        let inProject = Set(ordered.map(\.id))
        for var row in ordered {
            if let parent = parent(of: row) {
                row.parentName = parent.name
                if parent.projectID != project {
                    row.crossProjectParent = crossProjectParent(parent)
                } else if parent.parentID == nil, inProject.contains(parent.id) {
                    row.isNested = true
                    childrenByParent[parent.id, default: []].append(row)
                    continue
                }
            } else if let id = row.parentID, let name = workspaces[id] {
                row.parentName = name
            }
            tops.append(row)
        }
        return tops.flatMap { top -> [Row] in
            guard let children = childrenByParent[top.id] else { return [top] }
            var top = top
            top.children = Rollup(rows: children)
            top.childrenCollapsed = collapsedParents.contains(top.id)
            return [top] + children
        }
    }

    fileprivate static func workspaceKey(_ session: Session) -> String {
        switch session.workspace {
        case .root: "root"
        case .worktree(let path, _, _, _): path
        }
    }
}

extension SidebarModel {
    /// Everything of one session a `SidebarModel` depends on: its row (without the shared flag) plus what places it
    /// (project, creation time) and what decides other rows' shared flag (its folder). `DaemonStore` compares the
    /// changed session's footprints instead of building two models (#627), so a field the model starts to depend on
    /// must be part of this, or the sidebar misses its changes (`SidebarFootprintTests`).
    struct Footprint: Equatable {
        let row: Row
        let projectID: ProjectID
        let createdAt: Date
        let workspace: String
    }

    /// nil for an archived session: the model lists live sessions only, so an archived one (or none) shows nothing.
    static func footprint(of session: Session, byActivity: Bool, now: Date) -> Footprint? {
        guard session.status != .archived else { return nil }
        return Footprint(
            row: Row(session: session, shared: false, byActivity: byActivity, now: now), projectID: session.projectID,
            createdAt: session.createdAt, workspace: workspaceKey(session)
        )
    }
}

extension SidebarModel {
    /// One card of the iOS sessions list (#621): a group's header with its shown members (none while collapsed), or a
    /// top-level project on its own.
    public enum Card: Identifiable, Equatable, Sendable {
        case group(GroupHeader, members: [ProjectSection])
        case project(ProjectSection)

        public var id: Item.ItemID {
            switch self {
            case .group(let header, _): .group(header.id)
            case .project(let section): .project(section.id)
            }
        }
    }

    /// `items` (or a search's narrowing of them) folded into cards: each group header takes the projects that follow it
    /// in its group.
    public static func cards(_ items: [Item]) -> [Card] {
        var cards: [Card] = []
        for item in items {
            switch item {
            case .group(let header):
                cards.append(.group(header, members: []))
            case .project(let section):
                if let groupID = section.group?.id, case .group(let header, let members)? = cards.last, header.id == groupID {
                    cards[cards.count - 1] = .group(header, members: members + [section])
                } else {
                    cards.append(.project(section))
                }
            }
        }
        return cards
    }
}

extension SidebarModel {
    /// `items` narrowed to `query` (the iOS sessions list's search, #434), case- and diacritic-insensitive; a blank query
    /// keeps everything. A project whose name matches keeps all its rows; otherwise it keeps the rows whose name or
    /// `branch` matches, and stays while one does. A group stays while a member does, or
    /// with every member when its own name matches. Build the model without collapsed groups to search their projects.
    public func items(matching query: String, branch: (Row) -> String?) -> [Item] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        func matches(_ text: String?) -> Bool {
            text.map { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil } ?? false
        }
        func rowMatches(_ row: Row) -> Bool { matches(row.name) || matches(branch(row)) }
        func narrowed(_ section: ProjectSection) -> ProjectSection? {
            if matches(section.name) { return section }
            let kept = section.rows.filter(rowMatches)
            guard !kept.isEmpty else { return nil }
            // A kept child whose parent is filtered out is listed on its own (no tree line to a missing parent).
            let keptIDs = Set(kept.map(\.id))
            let rows = kept.map { row -> Row in
                var row = row
                if row.isNested, !row.parentID.map(keptIDs.contains)! { row.isNested = false }
                return row
            }
            return ProjectSection(
                id: section.id, name: section.name, rows: rows, workspace: section.workspace, group: section.group, isCollapsed: section.isCollapsed
            )
        }

        var result: [Item] = []
        var index = items.startIndex
        while index < items.endIndex {
            switch items[index] {
            case .project(let section):
                if let kept = narrowed(section) { result.append(.project(kept)) }
                index += 1
            case .group(let header):
                // The group's members follow its header up to the next group or top-level project.
                var members: [ProjectSection] = []
                index += 1
                while index < items.endIndex, case .project(let section) = items[index], section.group?.id == header.id {
                    members.append(section)
                    index += 1
                }
                let kept = matches(header.name) ? members : members.compactMap(narrowed)
                guard matches(header.name) || !kept.isEmpty else { continue }
                result.append(.group(header))
                result += kept.map(Item.project)
            }
        }
        return result
    }
}

extension SidebarModel {
    /// An agent of the session has been used: it has a conversation (now, or before a `/clear`), a turn in flight or a
    /// last exit, or the session is running, waiting or stopped. The agent `session.create`
    /// makes is unused until its first prompt.
    static func hasUsedAgent(_ session: Session) -> Bool {
        guard !session.agents.isEmpty else { return false }
        if [.running, .waiting, .stopped].contains(session.status) { return true }
        return session.agents.contains {
            $0.conversationID != nil || !$0.previousConversationIDs.isEmpty || $0.turn != nil || $0.lastExit != nil
        }
    }
}

extension SidebarModel.Row {
    fileprivate init(session: Session, shared: Bool, byActivity: Bool, awaitsLandingApproval: Bool = false, now: Date) {
        id = session.id
        name = session.name
        badge = SidebarModel.badge(for: session.status, unread: session.unread, limit: session.activeLimit(at: now), now: now)
        runningTasks = session.runningTasks
        outcome = session.outcome
        parentID = session.parentID
        plan = session.plan
        sharedWorkspace = shared
        orderingActivity = byActivity ? session.lastActivityAt : nil
        hasAgent = SidebarModel.hasUsedAgent(session)
        let first = session.firstPendingRequest
        pending = first?.request
        pendingAgentID = first?.agent
        git = session.git
        turnStartedAt = session.agents.compactMap(\.turnStartedAt).min()
        self.awaitsLandingApproval = awaitsLandingApproval
        glyph = SidebarModel.glyph(of: session, awaitsLandingApproval: awaitsLandingApproval, now: now)
        switch session.workspace {
        case .root: kind = .root
        case .worktree: kind = .worktree
        }
    }
}
