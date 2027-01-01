import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The account `session` names in its row: nil when it is the effective default.
@MainActor
func sidebarAccount(for session: Session, store: DaemonStore) -> SidebarAccountBadge? {
    SidebarRowInputs.account(
        for: session, projectDefault: store.projects.first { $0.id == session.projectID }?.defaultAccountID,
        globalDefaults: store.defaultAccountIDs, accounts: store.accounts
    ) { ProviderDisplay.name(for: store.providerInfo(for: $0)) }
}

/// The project's workspace as its header shows it (#1635); nil without one.
@MainActor
private func workspaceContent(of section: SidebarModel.ProjectSection, store: DaemonStore, slots: SlotQueue) -> SidebarRowContent? {
    section.workspace.map { row in
        SidebarRowInputs.content(for: row, session: store.session(row.id), slot: slots.status(for: row.id), landing: store.queuedLanding(of: row.id))
    }
}

/// A project header in its own view: it owns the hover state (so a pointer entering or leaving re-runs only this view,
/// not the sidebar's body). Selecting it shows the project page (#892). The menu and popover are the sidebar's.
private struct SidebarProjectHeader<Menu: View, PopoverContent: View>: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let slots: SlotQueue
    let icons: ProjectIconCache
    /// Read here (`isSelected`), never by the sidebar's body: a selection change re-runs only the two headers it touches.
    let scene: SceneModel
    let onNewSession: () -> Void
    let onToggleCollapse: () -> Void
    let showsPopover: Binding<Bool>
    @ViewBuilder let menu: () -> Menu
    @ViewBuilder let popover: () -> PopoverContent
    @State private var hover = SidebarHover()

    var body: some View {
        let project = store.projects.first { $0.id == section.id }
        let icon = ProjectIcon(resolved: project?.settings?.effectiveIcon)
        let iconData: Data? = if case .image(let token) = icon { icons.image(for: section.id, token: token) } else { nil }
        SidebarProjectHeaderView(
            projectName: section.name, icon: icon, iconImage: iconData.map { ProjectTileImage(project: section.id, data: $0) },
            tint: ProjectTint.shown(project?.settings),
            workspace: workspaceContent(of: section, store: store, slots: slots),
            rollup: section.rollup,
            collapsed: section.isCollapsed,
            showsTrunk: !section.isCollapsed && !section.rows.isEmpty,
            selected: scene.isSelected(project: section.id),
            hovering: hover.isHovering(section.id),
            leadingPadding: SidebarView.projectLeading(grouped: section.group != nil),
            onNewSession: onNewSession,
            onToggleCollapse: onToggleCollapse
        )
        .onHover { hovering in hover.set(section.id, hovering: hovering) }
        .contextMenu { menu() }
        .popover(isPresented: showsPopover) { popover() }
    }
}

/// The provider badge of `session` under the stored mode: nil when none qualifies.
@MainActor
func providerBadge(for session: Session?, store: DaemonStore, modeRaw: String) -> ProviderBadge.Label? {
    guard ProviderBadge.isShown(registeredProviders: store.providers.count), let session else { return nil }
    let project = store.projects.first { $0.id == session.projectID }
    guard let provider = ProviderBadge.provider(
        for: session, project: project, providers: store.providers, mode: ProviderBadgeMode(stored: modeRaw)) else { return nil }
    return ProviderBadge.label(for: provider, info: store.providerInfo(for: provider))
}

/// What the sidebar's sheets can name: the host's projects and groups.
private struct SidebarPresentationTargets: Equatable {
    let projects: [ProjectID]
    let groups: [GroupID]

    @MainActor init(store: DaemonStore) {
        projects = store.projects.map(\.id)
        groups = store.sidebar.entries.compactMap { if case .group(let group) = $0 { group.id } else { nil } }
    }
}

struct SidebarView: View {
    @Bindable var scene: SceneModel
    let host: HostScope
    /// The project editor's state (`scene.editingProject`): held here, a header's row can go and come back while it is open.
    @State private var editorFlow = ErrorMessage.editorFlow()
    /// The project `editorFlow` belongs to.
    @State private var editorProject: ProjectID?
    @State private var groupName: GroupNameRequest?
    @State private var sidebarHeight: CGFloat = 0
    /// The footer scroll area's height; a change re-reveals the selected row (the table shrinks from the bottom).
    @State private var footerHeight: CGFloat = 0
    /// The footer has a card, for the list to end behind.
    @State private var showsFooter = false
    /// The row being dragged (#304), set once the drag session runs (from `tracking.source`); nil when no sidebar drag
    /// is in flight.
    @State private var dragging: SidebarRowID?
    /// The insertion line under the pointer of the drag in flight.
    @State private var indicator: SidebarDrop.Indicator?
    /// The group header a project drag hovers (it would join that group): outlined, springs open when collapsed.
    @State private var targetGroup: GroupID?
    /// The group a project drag is in or would land in (`SidebarDrop.highlightedGroup`): outlined over its extent.
    @State private var highlightedGroup: GroupID?
    /// The drag's unobserved bookkeeping: the table's and rows' frames for the table-level drop, the drag's source row.
    @State private var tracking = SidebarDragTracking()
    /// The shown space's table: which rows are on screen, and the animated scroll to one.
    @State private var scroll = SidebarScroll()
    /// The spaces' tables on their track: a swipe moves it.
    @State private var pager = SpacePagerModel()
    /// The host's installed Xcodes for the session menus' Xcode submenu (#1067): read here, a menu builds only when open.
    @State private var installedXcodes: [XcodeInstall]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shellSidebar) private var shellSidebar
    private var isCollapsed: Bool { shellSidebar?.isCollapsed ?? false }
    private var footerOverlap: CGFloat { showsFooter ? SidebarFooter.listOverlap : 0 }

    /// The air above a group header: where one group (or a loose project) ends and the next begins.
    private static let groupTopSpace = Spacing.m
    /// The gap between group headers stacked in one table row (`SidebarListRow.groupRun`).
    private static let stackedGroupSpacing = Spacing.xs

    /// A project header's leading padding: a group member's tile is inset from its group header's glyph; an ungrouped
    /// project's lines up with it (#304).
    static func projectLeading(grouped: Bool) -> CGFloat {
        grouped ? SidebarMetrics.memberProjectLeading : SidebarMetrics.topLevelProjectLeading
    }

    var body: some View {
        VStack(spacing: 0) {
            // On the tab titles' line (`ShellSplitUITests` measures it).
            // Hidden, both are out of the keyboard's reach. The list disables itself, inside its sheets.
            Group {
                HostRow(scene: scene, host: host)
                if !HostStateModel(host.connection).replacesContent {
                    SpaceStrip(scene: scene, host: host, draggedRow: dragging, apply: apply)
                }
            }
            .disabled(isCollapsed)
            // Rows slide behind the footer card's rounded top, and the list ends there: further down they would show, and
            // take clicks, in the gutters beside and below the card (#1623).
            content.safeAreaPadding(.bottom, footerOverlap)
            SidebarFooter(scene: scene, host: host, sidebarHeight: sidebarHeight, onHeightChange: { footerHeight = $0 })
                .disabled(isCollapsed)
                .onGeometryChange(for: Bool.self) { $0.size.height > SidebarFooter.listOverlap } action: { showsFooter = $0 }
                .padding(.top, -footerOverlap)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarHeight = $0 }
        .onSpaceGestures(isEnabled: switchesSpaces) { pan in
            let order = host.store.sidebar.spaces.map(\.id)
            let store = host.store
            pager.pan(pan, in: order, reduceMotion: reduceMotion, chose: { scene.landingSpace = $0 }, landed: { scene.landSpace(in: store) })
        } step: {
            scene.showAdjacentSpace($0, in: host.store)
        }
        .toolbar {
            if let shellSidebar {
                ToolbarItem(placement: .navigation) {
                    ShellSidebarToolbarItem(sidebar: shellSidebar) {
                        if !HostStateModel(host.connection).replacesContent {
                            addMenu.toolbarGlass(width: 43, isMenu: true)
                            SidebarSortMenu(scene: scene, host: host).toolbarGlass(width: 49, isMenu: true)
                        }
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }

    /// The strip shows, so a swipe or a mouse button over the sidebar has somewhere to go (#1581).
    private var switchesSpaces: Bool {
        !isCollapsed && host.store.sidebar.spaces.count > 1 && !HostStateModel(host.connection).replacesContent
    }

    private var addMenu: some View {
        Menu {
            Button("Project…") { scene.requestAddProject() }
                .accessibilityIdentifier("sidebar-add-project")
            Button("Group") { groupName = GroupNameRequest(mode: .create(project: nil)) }
                .accessibilityIdentifier("sidebar-add-group")
        } label: {
            Label("Add", systemImage: "plus")
        }
        .help("Add a project or a group")
        .accessibilityIdentifier("sidebar-add-menu")
    }

    @ViewBuilder
    private var content: some View {
        let state = HostStateModel(host.connection)
        if state.replacesContent {
            // A remote that isn't connected: its state, never its last-known (stale) projects and sessions.
            HostStateView(connection: host.connection, style: .compact)
                .disabled(isCollapsed)
        } else {
            sessionList
        }
    }

    private func placement(of problem: DatabaseProblemPresentation) -> DatabaseProblemPresentation.Placement? {
        problem.placement(hasProjects: !host.store.projects.isEmpty, hasGroups: !host.store.sidebar.entries.isEmpty)
    }

    /// #1515: the host couldn't load its projects.
    private var databaseProblem: DatabaseProblemPresentation? {
        host.store.databaseProblem.map { DatabaseProblemPresentation($0, hostName: host.connection.name) }
    }

    /// What one space's table shows.
    private struct SpaceRows {
        let model: SidebarModel
        let rows: [SidebarRow]
        /// One entry per table row.
        let listRows: [SidebarListRow]
        let sections: [ProjectID: SidebarModel.ProjectSection]

        init(_ model: SidebarModel) {
            self.model = model
            rows = SidebarRow.rows(of: model)
            listRows = SidebarListRow.rows(rows)
            sections = Dictionary(model.sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func spaceRows(_ space: SpaceID?) -> SpaceRows {
        let store = host.store
        return SpaceRows(SidebarModel(
            projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar,
            collapsedGroups: scene.collapsedGroupIDs, collapsedProjects: scene.collapsedProjectIDs,
            collapsedParents: scene.collapsedParentIDs, keeping: scene.archiving,
            landingApprovals: store.landingApprovals, space: space
        ))
    }

    private var sessionList: some View {
        let layout = host.store.sidebar
        let space = scene.shownSpace(in: layout)
        let shown = spaceRows(space)
        let updates = SidebarHiddenUpdates.updates(for: shown.listRows.map { $0.rows(in: shown.rows) }, in: shown.model)
        scroll.show(space)
        return SpacePager(model: pager, space: space, order: layout.spaces.map(\.id), landing: { scene.landingSpace }, isBuilt: { page in
            scroll.hasRows(page) || spaceRows(page).listRows.isEmpty
        }, page: { page in
            table(page == space ? shown : spaceRows(page))
        })
        // From here on it is the sidebar's, not one space's table: a switch neither closes a sheet nor slides these.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracking.list = $0 }
        .mask { SidebarFade() }
        .overlay { SidebarUpdateHints(scroll: scroll, updates: updates) }
        // Hidden, its rows and buttons are out of the keyboard's reach; its sheets (outside this) stay live.
        .disabled(isCollapsed)
        .background { SidebarSelectionReveal(scene: scene, scroll: scroll, rows: shown.listRows.map(\.id)).id(space).id(host.ref) }
        .onChange(of: scene.editingProject, initial: true) { _, editing in
            // Another project's editor starts over: a choice still running for the first one neither blocks it nor fails in it.
            if let editing, editing != editorProject {
                editorFlow.isPresented = false
                editorFlow = ErrorMessage.editorFlow()
                editorProject = editing
            }
            editorFlow.isPresented = editing != nil
        }
        .sheet(item: $groupName) { request in
            GroupNameSheet(request: request, host: host, space: scene.shownSpace(in: host.store.sidebar))
        }
        // The archive questions are the window's (`SceneModel.confirmingArchive|childArchive|dirtyArchive`), presented by `RootView`.
        // A project or group removed here or by another client closes the sheet naming it.
        .onChange(of: SidebarPresentationTargets(store: host.store)) { _, targets in dropStalePresentations(targets) }
        .onChange(of: host.ref) { endDrag() }
        .task(id: InstalledXcodes.key(host)) {
            installedXcodes = await InstalledXcodes.read(host.store)
        }
        // The drag's safety net: a cancelled drag (released outside the table or the window) reports `.ended` only once
        // its image has slid back, ~2 s after the release (VM-traced); Esc is untraced. Like a tab drag (#265), two
        // released-button ticks end it (`TabDragWatchdog`), so rows never stay dimmed after the button is up.
        .task(id: dragging) {
            guard dragging != nil else { return }
            var watchdog = TabDragWatchdog()
            while !Task.isCancelled {
                try? await Task.sleep(for: TabDragWatchdog.interval)
                guard !Task.isCancelled else { return }
                if watchdog.tick(mouseDown: NSEvent.pressedMouseButtons & 1 != 0) {
                    endDrag()
                    return
                }
            }
        }
    }

    /// One space's rows in our own table (`SidebarTable`, ADR 0075): session rows drawn, headers hosted. The drop, its
    /// feedback and the empty states stay SwiftUI's, on the table as they were on the table.
    private func table(_ content: SpaceRows) -> some View {
        let store = host.store
        let layout = store.sidebar
        let (model, rows, listRows, sections) = (content.model, content.rows, content.listRows, content.sections)
        let slots = rows.map(\.slot)
        let separated = SidebarListRow.separatedProjects(rows)
        // Read here, in the body: a drag rebuilds the rows it dims.
        let dimmed: Set<SidebarRowID> = dragging == nil ? [] : Set(rows.filter { dims($0.slot) }.map(\.id))
        return SidebarTable(
            rows: listRows, separated: separated, groupTopSpace: Self.groupTopSpace, stackedGroupSpacing: Self.stackedGroupSpacing,
            dimmed: dimmed, sessionDragHelp: SidebarDrop.disabledHelp(.session, in: layout),
            projectDragHelp: SidebarDrop.disabledHelp(.project, in: layout),
            bottomInset: footerOverlap, footerHeight: footerHeight, host: host, scene: scene, scroll: scroll, tracking: tracking,
            actions: SidebarTable.Actions(
                hosted: { hostedRow($0, first: listRows.first?.id, separated: separated, store: store, layout: layout, sections: sections) },
                menu: { row, project in AnyView(rowMenu(row, store: store, section: sections[project], layout: layout)) },
                respond: { respond(to: $0, store: store) },
                toggleChildren: { setParent($0.id, collapsed: !$0.childrenCollapsed) },
                openParent: { select(.session($0)) },
                dragImage: { dragImage(of: $0, store: store) },
                dragBegan: { id in
                    tracking.source = id
                    if dragging != id { dragging = id }
                },
                dragEnded: { endDrag() }
            ),
            // What `hostedRow` takes from here by value, beyond its row: the rest it reads when it draws.
            hostedContext: AnyHashable([
                AnyHashable(targetGroup), AnyHashable(SidebarDrop.disabledHelp(.group, in: layout)),
                AnyHashable(SidebarDrop.disabledHelp(.project, in: layout)), AnyHashable(ObjectIdentifier(editorFlow)),
                AnyHashable(reduceMotion), AnyHashable(host.ref),
            ])
        )
        // The rows end behind the footer card (`bottomInset`), not above it.
        .ignoresSafeArea(.container, edges: .bottom)
        .onDragSessionUpdated { drag in
            // A header's drag (SwiftUI's): the row whose payload SwiftUI asked for. A session row's is the table's own.
            switch drag.phase {
            case .initial, .active:
                if let source = tracking.source, dragging != source { dragging = source }
            case .ended, .dataTransferCompleted:
                endDrag()
            default:
                break
            }
        }
        // The drop is the whole table's, as it was the table's.
        .dropDestination(for: SidebarDragPayload.self) { items, session in
            listDrop(items, at: session.location, rows: slots, layout: layout, sections: sections)
        }
        .onDropSessionUpdated { session in
            switch session.phase {
            case .entering, .active:
                // A drag whose start went unreported is known once it is over the rows.
                if dragging == nil, let source = tracking.source { dragging = source }
                guard let hit = tracking.hit(session.location, rows: slots) else { return clearHover() }
                hover(hit.row, fraction: hit.fraction, rows: slots, layout: layout)
            default:
                clearHover()
            }
        }
        .overlay(alignment: .topLeading) {
            SidebarDragFeedback(
                indicator: indicator,
                highlightedGroup: highlightedGroup, targetGroup: targetGroup,
                insetLeading: insetLineLeading(rows: slots),
                frames: tracking.frames, list: tracking.list, rows: slots
            )
        }
        .overlay {
            if let problem = databaseProblem, placement(of: problem) == .emptyState {
                DatabaseProblemEmptyState(problem)
            } else if model.items.isEmpty {
                ContentUnavailableView(
                    "No Projects", systemImage: "folder.badge.plus", description: Text("Add a folder to get started.")
                )
                .emptyStateFill()
            }
        }
    }

    /// A project header or a run of group headers for the table: the views the table showed, each its own drag source and
    /// accessibility container (#174), filling the table row.
    private func hostedRow(
        _ listRow: SidebarListRow, first: SidebarRowID?, separated: Set<SidebarRowID>, store: DaemonStore, layout: SidebarLayout,
        sections: [ProjectID: SidebarModel.ProjectSection]
    ) -> AnyView {
        if let headers = listRow.headers {
            return AnyView(
                VStack(alignment: .leading, spacing: Self.stackedGroupSpacing) {
                    ForEach(headers) { header in
                        let row = SidebarRow.group(header)
                        let source = dragSource(row, layout: layout)
                        groupHeader(header, layout: layout, dragSource: source)
                            .opacity(dims(row.slot) ? 0.45 : 1)
                            .modifier(source)
                            .accessibilityElement(children: .contain)
                    }
                }
                .padding(.top, listRow.id == first ? 0 : Self.groupTopSpace)
                // A lone header in a row at the floor sits in its middle, as in the table.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .ignoresSafeArea()
            )
        }
        guard case .row(let row) = listRow, case .project(let section) = row else { return AnyView(EmptyView()) }
        return AnyView(
            header(section)
                .padding(.top, separated.contains(row.id) ? Self.groupTopSpace : 0)
                .opacity(dims(row.slot) ? 0.45 : 1)
                // No `.draggable` and no tap gesture: the press on a project header reaches the table, which selects the
                // row and drags it, as it does a session row (a SwiftUI drag never started there, VM-tested).
                .modifier(SidebarDragDisabledHelp(text: SidebarDrop.disabledHelp(.project, in: layout)))
                .accessibilityElement(children: .contain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
        )
    }

    /// What follows the pointer while the table drags a row: a session's glyph and title, a project's header without the
    /// trunk stub (a lone connector under the tile looks broken), as a bitmap.
    private func dragImage(of row: SidebarRow, store: DaemonStore) -> NSImage? {
        if case .project(let section) = row {
            let project = store.projects.first { $0.id == section.id }
            let icon = ProjectIcon(resolved: project?.settings?.effectiveIcon)
            let iconData: Data? = if case .image(let token) = icon { host.projectIcons.image(for: section.id, token: token) } else { nil }
            let view = SidebarProjectHeaderView(
                projectName: section.name, icon: icon, iconImage: iconData.map { ProjectTileImage(project: section.id, data: $0) },
                tint: ProjectTint.shown(project?.settings), workspace: workspaceContent(of: section, store: store, slots: host.slots),
                rollup: section.rollup, collapsed: section.isCollapsed,
                showsTrunk: false, selected: false, hovering: false,
                leadingPadding: SidebarMetrics.headerHorizontalPadding, onNewSession: nil
            )
            .fixedSize()
            return SidebarDragImage.render(view, appearance: NSApp.effectiveAppearance)
        }
        guard case .session(let sessionRow, _, _, _, _) = row else { return nil }
        let content = SidebarRowInputs.content(
            for: sessionRow, session: store.session(sessionRow.id), account: nil, slot: host.slots.status(for: sessionRow.id),
            landing: store.queuedLanding(of: sessionRow.id)
        )
        return SidebarDragImage.render(SidebarSessionDragPreview(content: content, title: content.name), appearance: NSApp.effectiveAppearance)
    }

    // MARK: Rows

    /// While dragging (approved UX): a dragged project or group dims with what travels with it; a dragged session dims
    /// everything outside its project (it can only move within it).
    private func dims(_ slot: SidebarDrop.Slot) -> Bool {
        switch dragging {
        case nil: false
        case .project(let project): slot.project == project
        case .group(let group): slot.group == group
        case .session(let session): slot.project != host.store.session(session)?.projectID
        }
    }

    private func dragSource(_ row: SidebarRow, layout: SidebarLayout) -> SidebarDragSource {
        SidebarDragSource(id: row.id, disabledHelp: SidebarDrop.disabledHelp(SidebarDragPayload(id: row.id).kind, in: layout), tracking: tracking)
    }

    private func groupHeader(_ header: SidebarModel.GroupHeader, layout: SidebarLayout, dragSource: SidebarDragSource) -> some View {
        SidebarGroupHeader(
            header: header,
            dragSource: dragSource,
            targeted: targetGroup == header.id,
            toggle: { setGroup(header.id, collapsed: !header.isCollapsed) },
            springOpen: { setGroup(header.id, collapsed: false) },
            menu: { groupMenu(header) }
        )
    }

    private func setProject(_ id: ProjectID, collapsed: Bool) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.state.setProject(id, collapsed: collapsed)
        }
    }

    private func setParent(_ id: SessionID, collapsed: Bool) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.state.setParent(id, collapsed: collapsed)
        }
    }

    private func setGroup(_ id: GroupID, collapsed: Bool) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.state.setGroup(id, collapsed: collapsed)
        }
    }

    /// The group header's "＋" menu and context menu (same items).
    @ViewBuilder
    private func groupMenu(_ header: SidebarModel.GroupHeader) -> some View {
        Button("Add Project…") { scene.requestAddProject(group: header.id) }
        .accessibilityIdentifier("group-menu-add-project")
        Button("New Group…") { groupName = GroupNameRequest(mode: .create(project: nil)) }
            .accessibilityIdentifier("group-menu-new-group")
        moveToSpaceMenu(.group(header.id))
        Divider()
        Button("Rename Group…") { groupName = GroupNameRequest(mode: .rename(header.id, current: header.name)) }
            .accessibilityIdentifier("group-menu-rename")
        // No confirmation: the projects stay, ungrouped, where the group was.
        Button("Delete Group") { apply([.deleteGroup(header.id)]) }
            .accessibilityIdentifier("group-menu-delete")
    }

    /// Closes New Group / Rename Group once the project or group it names is gone.
    private func dropStalePresentations(_ targets: SidebarPresentationTargets) {
        if let request = groupName, request.isStale(groups: targets.groups, projects: targets.projects) { groupName = nil }
    }

    // MARK: Drag

    private func endDrag() {
        tracking.source = nil
        if dragging != nil { dragging = nil }
        clearHover()
    }

    private func clearHover() {
        if indicator != nil { indicator = nil }
        if targetGroup != nil { targetGroup = nil }
        if highlightedGroup != nil { highlightedGroup = nil }
    }

    /// An inset line's leading edge in its row: a session drag's at its project's session titles, else at a member's tile.
    private func insetLineLeading(rows: [SidebarDrop.Slot]) -> CGFloat {
        guard case .session = dragging, let indicator else { return SidebarMetrics.memberProjectLeading }
        let grouped = rows.first { $0.id == indicator.row }?.group != nil
        return SidebarMetrics.sessionTextInset(projectLeading: Self.projectLeading(grouped: grouped))
    }

    /// The drag hovers `row` at `fraction` of its height: the insertion line, or the group header it would join.
    private func hover(_ row: SidebarRowID, fraction: Double, rows: [SidebarDrop.Slot], layout: SidebarLayout) {
        guard let dragging else { return clearHover() }
        let hover = SidebarDrop.hover(dragging: dragging, over: row, fraction: fraction, rows: rows)
        let line = hover.flatMap { SidebarDrop.indicator(dragging: dragging, at: $0, rows: rows, layout: layout) }
        let group: GroupID? = if case .intoGroup(let id) = hover, SidebarDrop.canDrag(.project, in: layout) { id } else { nil }
        let highlighted = SidebarDrop.highlightedGroup(dragging: dragging, at: hover, rows: rows, layout: layout)
        if line != indicator { indicator = line }
        if group != targetGroup { targetGroup = group }
        if highlighted != highlightedGroup { highlightedGroup = highlighted }
    }

    /// A drop on the table at `location` (its space) lands on the row under it. The drag session may report its end
    /// before this runs, so the dragged row comes from the payload, not `dragging`.
    private func listDrop(
        _ items: [SidebarDragPayload], at location: CGPoint, rows: [SidebarDrop.Slot], layout: SidebarLayout,
        sections: [ProjectID: SidebarModel.ProjectSection]
    ) {
        endDrag()
        guard let item = items.first, let hit = tracking.hit(location, rows: rows) else { return }
        if let clicked = SidebarDrop.slippedClick(dragging: item.id, releasedOver: hit) { return select(clicked) }
        guard let hover = SidebarDrop.hover(dragging: item.id, over: hit.row, fraction: hit.fraction, rows: rows) else { return }
        // A child dropped outside its parent's run detaches: asked first, nothing moves until the person confirms.
        if let confirmation = SidebarDrop.detachConfirmation(
            for: item.id, at: hover, rows: rows, layout: layout, sections: Array(sections.values)) {
            scene.confirmingDetach = confirmation
            return
        }
        apply(SidebarDrop.ops(dragging: item.id, at: hover, rows: rows, layout: layout))
    }

    /// Selects what a click on `row` would: a session, or a project header's page (#892).
    private func select(_ row: SidebarRowID) {
        switch row {
        case .session(let id): scene.selectedSessionID = id
        case .project(let id): scene.selectedProjectID = id
        case .group: break
        }
    }

    /// Sends `ops` (nothing for none); a refusal shows in the window's alert.
    private func apply(_ ops: [SidebarOp]) {
        guard !ops.isEmpty else { return }
        let store = host.store
        Task {
            do { _ = try await store.applySidebar(ops) } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    // MARK: Pieces

    /// Tile and name (the home is its own row, #892); it sets `project-header-<name>` and `new-session-<name>` itself.
    private func header(_ section: SidebarModel.ProjectSection) -> some View {
        SidebarProjectHeader(
            section: section, store: host.store, slots: host.slots, icons: host.projectIcons, scene: scene,
            onNewSession: { scene.requestNewSession(in: section.id) },
            onToggleCollapse: { setProject(section.id, collapsed: !section.isCollapsed) },
            showsPopover: editorBinding(section.id),
            menu: { headerMenu(section) },
            popover: { headerPopover(section) }
        )
    }

    /// Move to Group ▸: every group (the current one checked; choosing it does nothing), New Group… (made with this
    /// project in it), Remove from Group while grouped. The same ops a drag sends. Items inside a submenu get no
    /// accessibility id on macOS 27 (they read `menuAction:`): UI tests take them by title under `project-menu-move`.
    private func moveToGroupMenu(_ project: ProjectID, layout: SidebarLayout) -> some View {
        let menu = MoveToGroupMenu(project: project, layout: layout)
        return Menu("Move to Group") {
            ForEach(menu.items) { item in
                Toggle(item.name, isOn: Binding(
                    get: { item.isCurrent },
                    set: { _ in apply(MoveToGroupMenu.ops(moving: project, to: item.id, in: host.store.sidebar)) }
                ))
            }
            if !menu.items.isEmpty { Divider() }
            Button("New Group…") { groupName = GroupNameRequest(mode: .create(project: project)) }
            if menu.offersRemove {
                Button("Remove from Group") { apply(MoveToGroupMenu.opsRemoving(project, in: host.store.sidebar)) }
            }
        }
        .accessibilityIdentifier("project-menu-move")
    }

    /// Move to Space ▸ (#1580): only with several. By title in UI tests, as Move to Group's items.
    @ViewBuilder
    private func moveToSpaceMenu(_ row: SidebarRowID) -> some View {
        let menu = MoveToSpaceMenu(moving: row, in: host.store.sidebar)
        if !menu.items.isEmpty {
            Menu("Move to Space") {
                ForEach(menu.items) { item in
                    Toggle(item.name, isOn: Binding(
                        get: { item.isCurrent },
                        set: { _ in apply(MoveToSpaceMenu.ops(moving: row, to: item.id, in: host.store.sidebar)) }
                    ))
                }
            }
            .accessibilityIdentifier("sidebar-menu-move-to-space")
        }
    }

    @ViewBuilder
    private func headerMenu(_ section: SidebarModel.ProjectSection) -> some View {
        let store = host.store
        let project = store.projects.first { $0.id == section.id }
        Button("New Session…") { scene.requestNewSession(in: section.id) }
            .accessibilityIdentifier("project-menu-new-session")
        if let project {
            Button("Edit Project…") { scene.editingProject = project.id }
                .accessibilityIdentifier("project-menu-edit")
        }
        Divider()
        moveToGroupMenu(section.id, layout: store.sidebar)
        moveToSpaceMenu(.project(section.id))
        Button("Project Settings…") { WorkspaceActions(store: host.store, scene: scene).showProjectSettings(section.id) }
            .accessibilityIdentifier("project-settings-\(section.name)")
        if let project, store.canSetUp(project) {
            Button("Set Up Project…") { Task { await WorkspaceActions(store: store, scene: scene).setUpProject(project.id) } }
                .accessibilityIdentifier("project-menu-set-up")
        }
        if let project, AccountPickerModel.offersChoice(
            accounts: ProviderAccounts.accounts(for: ProviderAccounts.provider(of: project), in: store.accounts),
            projectDefault: project.defaultAccountID,
            globalDefault: ProviderAccounts.globalDefault(for: ProviderAccounts.provider(of: project), in: store.defaultAccountIDs)) {
            defaultAccountPicker(project, store: store)
        }
        if host.trust.needsReview(section.id), let status = host.trust.status(for: section.id) {
            Button("Review Commands…") { scene.trustReview = SceneModel.TrustReview(status: status) }
        }
        if host.trust.isTrusted(section.id) {
            Button("Revoke Trust", role: .destructive) {
                Task {
                    do { try await host.trust.revoke(section.id) } catch {
                        scene.errorMessage = ErrorMessage.text(for: error)
                    }
                }
            }
        }
        if let project {
            Divider()
            Button("Remove Project…", role: .destructive) {
                scene.confirmingRemoveProject = RemoveProjectConfirmation(
                    project: project, sessions: store.sessions, queue: store.mergeQueue(of: project.id))
            }
            .accessibilityIdentifier("project-remove-\(section.name)")
        }
    }

    @ViewBuilder
    private func headerPopover(_ section: SidebarModel.ProjectSection) -> some View {
        if let project = host.store.projects.first(where: { $0.id == section.id }) {
            ProjectEditor(project: project, scene: scene, host: host, flow: editorFlow) { scene.editingProject = project.id }
        }
    }

    /// The account new sessions in the project start with: nil inherits the global default, `default` is an explicit
    /// Default. The selection is the raw value (no tag normalization), so the two stay distinct.
    private func defaultAccountPicker(_ project: Project, store: DaemonStore) -> some View {
        let selection = Binding<AccountID?>(
            // A System id of any spelling (`default`, `default:<provider>`) is the one System entry.
            get: { project.defaultAccountID.map { Account.isSystem($0) ? Account.defaultID : $0 } },
            set: { id in
                Task {
                    do { try await store.setProjectDefaultAccount(project.id, accountID: id) } catch {
                        scene.errorMessage = ErrorMessage.text(for: error)
                    }
                }
            }
        )
        return Picker("Default Account", selection: selection) {
            // A default whose account is gone still has a tag (an "Unavailable account" entry) until another is picked.
            // The project's provider's accounts and global default only: the daemon refuses another provider's.
            let provider = ProviderAccounts.provider(of: project)
            let entries = AccountPickerModel.projectEntries(
                accounts: ProviderAccounts.accounts(for: provider, in: store.accounts), selection: project.defaultAccountID,
                global: ProviderAccounts.globalDefault(for: provider, in: store.defaultAccountIDs))
            ForEach(entries) { entry in
                AccountPickerEntryRow(entry: entry, showsSubtitle: false).tag(entry.accountID)
            }
        }
        .accessibilityIdentifier("project-default-account")
    }

    /// A session row's menu.
    @ViewBuilder
    private func rowMenu(
        _ row: SidebarModel.Row, store: DaemonStore, section: SidebarModel.ProjectSection?, layout: SidebarLayout
    ) -> some View {
        if let session = store.session(row.id) {
            Button("Rename…") { scene.requestRename(session.id) }
                .disabled(!RenameSessionModel.canRename(session))
                .accessibilityIdentifier("session-menu-rename")
            Button("New Session…") { scene.requestNewSession(in: session.projectID) }
            // The path is on the host's Mac: only This Mac's can be revealed here.
            if host.ref == .local, case let .worktree(path, _, _, _) = session.workspace {
                Button("Reveal Worktree in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            if let agent = accountMenuAgent(of: session, store: store) {
                SessionAccountMenu(sessionID: session.id, agent: agent, scene: scene, host: host)
            }
            SessionXcodeMenu(
                session: session, projectChoice: store.project(session.projectID)?.xcode, installed: installedXcodes, scene: scene,
                host: host)
            hierarchyItems(row, store: store, section: section, layout: layout)
            Divider()
            // Asks only when something still runs (#836): `WorkspaceActions.requestArchive`.
            Button("Archive", role: .destructive) {
                let actions = WorkspaceActions(store: store, scene: scene)
                Task { await actions.requestArchive(session) }
            }
        }
    }

    /// The hierarchy's row-menu items (#704): a parent's Collapse/Expand Children and its spawn budget (line + revoke); a
    /// child's Detach, which always asks first.
    @ViewBuilder
    private func hierarchyItems(
        _ row: SidebarModel.Row, store: DaemonStore, section: SidebarModel.ProjectSection?, layout: SidebarLayout
    ) -> some View {
        if row.children != nil || row.plan != nil || row.parentName != nil { Divider() }
        if row.children != nil {
            Button(row.childrenCollapsed ? "Expand Children" : "Collapse Children") {
                setParent(row.id, collapsed: !row.childrenCollapsed)
            }
            .accessibilityIdentifier("session-menu-collapse-children")
        }
        if let plan = row.plan {
            Text(plan.menuLabel)
            Button("End Session Plan") {
                Task {
                    do { try await store.revokeSpawnPlan(sessionID: row.id) } catch {
                        scene.errorMessage = ErrorMessage.text(for: error)
                    }
                }
            }
            .accessibilityIdentifier("session-menu-revoke-plan")
        }
        if let parent = row.parentName {
            // A child of another project's session is top-level here: detaching moves nothing.
            let confirmation = section.flatMap { DetachConfirmation.forMenu(row: row, in: $0, layout: layout) }
                ?? DetachConfirmation(child: row.id, childName: row.name, parentName: parent)
            Button(DetachConfirmation.menuTitle(parent: parent)) { scene.confirmingDetach = confirmation }
                .accessibilityIdentifier("session-menu-detach")
        }
    }

    // MARK: Actions

    /// The agent the Account menu is about: the session's only one (with several, each has its own account), when its
    /// provider has an account beyond System or it is pinned to one.
    private func accountMenuAgent(of session: Session, store: DaemonStore) -> Agent? {
        guard let agent = session.soleAgent else { return nil }
        let offers = agent.accountID != nil
            || ProviderAccounts.accounts(for: agent.resolvedProvider, in: store.accounts).contains { !Account.isSystem($0.id) }
        return offers ? agent : nil
    }

    /// Allow / Deny for the row's pending approval: answered to the agent holding it (a request already gone counts as
    /// done); a failure shows in the window's alert. Nil when nothing the row can answer waits. `.notLoaded` (the host
    /// went reconnecting under the click) sends nothing and leaves the row as it is.
    private func respond(to row: SidebarModel.Row, store: DaemonStore) -> ((PermissionDecision) -> Void)? {
        guard let requestID = SidebarRowInputs.respondableRequest(row), let agent = row.pendingAgentID else { return nil }
        let session = row.id
        return { decision in
            Task {
                do { try await store.respondToPending(session: session, agent: agent, requestID: requestID, decision: decision) } catch {
                    scene.errorMessage = ErrorMessage.text(for: error)
                }
            }
        }
    }

    private func editorBinding(_ id: ProjectID) -> Binding<Bool> {
        Binding(get: { scene.editingProject == id }, set: { if !$0 { scene.editingProject = nil } })
    }
}
