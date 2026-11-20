import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A session row in its own view: its account and provider read the session, so only this row follows that session's
/// changes and the list (built from `sidebarSessions`) isn't re-run by them. The row's id (`session-row-<name>`) is set
/// by `SidebarSessionRowView` on its text block; never on this wrapper. Its queue chip reads the host's `SlotQueue`
/// here too (#192): only this session's status, so a push re-runs only the rows whose status changed (#633).
private struct SidebarSessionRow: View {
    let row: SidebarModel.Row
    let store: DaemonStore
    let slots: SlotQueue
    /// An auto-renamed title typing in (#233), with the window's.
    let titles: TitleRevealCenter
    let respond: ((PermissionDecision) -> Void)?
    /// Its project header's leading padding (top level or group member): the title stays in line with the project name.
    let projectLeading: CGFloat
    @AppStorage(ProviderBadgeMode.storageKey) private var providerBadgeMode = ProviderBadgeMode.default.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.textMotion) private var textMotion

    var body: some View {
        let session = store.session(row.id)
        let content = SidebarRowInputs.content(
            for: row, session: session, account: session.flatMap { sidebarAccount(for: $0, store: store) },
            slot: slots.status(for: row.id)
        )
        SidebarSessionRowView(
            content: content,
            // Drawn typing in; the row's label stays the whole name.
            title: titles.title(
                for: row.id, name: content.name, animated: Motion.animatesText(reduceMotion: reduceMotion, textMotion: textMotion)),
            providerBadge: providerBadge(for: session, store: store, modeRaw: providerBadgeMode),
            leadingInset: SidebarMetrics.sessionTextInset(projectLeading: projectLeading),
            rowID: "session-row-\(row.name)", respond: respond
        )
    }
}

/// The account `session` names in its row or (for a home) its project header: nil when it is the effective default.
@MainActor
private func sidebarAccount(for session: Session, store: DaemonStore) -> SidebarAccountBadge? {
    SidebarRowInputs.account(
        for: session, projectDefault: store.projects.first { $0.id == session.projectID }?.defaultAccountID,
        globalDefaults: store.defaultAccountIDs, accounts: store.accounts
    ) { ProviderDisplay.name(for: store.providerInfo(for: $0)) }
}

/// A project header in its own view: it owns the hover state (so a pointer entering or leaving re-runs only this view,
/// not the List body) and reads the home session, its account and provider badge itself. The menu, popover and
/// responder are the sidebar's. The home's queue chip reads the host's `SlotQueue` here (#192).
private struct SidebarProjectHeader<Menu: View, PopoverContent: View>: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let slots: SlotQueue
    let icons: ProjectIconCache
    /// Read here (`isSelected`), never by the List body: a selection change re-runs only the two headers it touches.
    let scene: SceneModel
    let onNewSession: () -> Void
    let respond: (SidebarModel.Row) -> ((PermissionDecision) -> Void)?
    let showsPopover: Binding<Bool>
    @ViewBuilder let menu: () -> Menu
    @ViewBuilder let popover: () -> PopoverContent
    @State private var hover = SidebarHover()
    @AppStorage(ProviderBadgeMode.storageKey) private var providerBadgeMode = ProviderBadgeMode.default.rawValue

    var body: some View {
        let homeSession = section.home.flatMap { store.session($0.id) }
        let project = store.projects.first { $0.id == section.id }
        let icon = ProjectIcon(resolved: project?.settings?.effectiveIcon)
        let iconData: Data? = if case .image(let token) = icon { icons.image(for: section.id, token: token) } else { nil }
        SidebarProjectHeaderView(
            projectName: section.name, icon: icon, iconImage: iconData.map { ProjectTileImage(project: section.id, data: $0) },
            tint: ProjectTint.shown(project?.settings),
            home: section.home.map {
                SidebarRowInputs.content(
                    for: $0, session: homeSession, account: homeSession.flatMap { sidebarAccount(for: $0, store: store) },
                    slot: slots.status(for: $0.id)
                )
            },
            providerBadge: providerBadge(for: homeSession, store: store, modeRaw: providerBadgeMode),
            selected: section.home.map { scene.isSelected($0.id) } ?? false,
            hovering: hover.isHovering(section.id),
            leadingPadding: SidebarView.projectLeading(grouped: section.group != nil),
            onNewSession: onNewSession,
            respond: section.home.flatMap(respond)
        )
        .onHover { hovering in hover.set(section.id, hovering: hovering) }
        .contextMenu { menu() }
        .popover(isPresented: showsPopover) { popover() }
    }
}

/// The provider badge of `session` under the stored mode: nil when none qualifies.
@MainActor
private func providerBadge(for session: Session?, store: DaemonStore, modeRaw: String) -> ProviderBadge.Label? {
    guard ProviderBadge.isShown(registeredProviders: store.providers.count), let session else { return nil }
    let project = store.projects.first { $0.id == session.projectID }
    guard let provider = ProviderBadge.provider(
        for: session, project: project, providers: store.providers, mode: ProviderBadgeMode(stored: modeRaw)) else { return nil }
    return ProviderBadge.label(for: provider, info: store.providerInfo(for: provider))
}

/// A sidebar row's drag source (#304): a plain `.draggable` whose payload SwiftUI asks for when a drag begins (noted
/// in `tracking.source`); while the row's kind can't move (`SidebarDrop.disabledHelp` non-nil) no `.draggable`, only
/// that help line. Not `.draggable(containerItemID:)` nor the `Identifiable` item form: inside `List(selection:)` either
/// stops a click selecting the row (VM-bisected, macOS 27), as does `.reorderable()`.
///
/// The two branches swap the row's identity when a sort mode changes (hover state restarts; sheets, popovers and
/// selection live outside the row). Kept: the plain `.draggable` has no `isEnabled:` form in the macOS 27 SDK and the
/// forms that can decline a drag (an optional `Identifiable` item) break click selection.
private struct SidebarDragSource: ViewModifier {
    let id: SidebarRowID
    /// Why this row can't be dragged now; nil = draggable.
    let disabledHelp: String?
    let tracking: SidebarDragTracking

    func body(content: Content) -> some View {
        if let disabledHelp {
            content.help(disabledHelp)
        } else {
            content.draggable(payload())
        }
    }

    private func payload() -> SidebarDragPayload {
        tracking.source = id
        return SidebarDragPayload(id: id)
    }
}

/// Records a sidebar row's frame in the window (`.global`) while it is on screen, from its background: an
/// `onGeometryChange` on the row itself stops a click selecting it (VM-bisected, macOS 27); a background doesn't.
/// Appearances are counted, frames never dropped: a List moving a row to a new cell (same state) may report the new
/// frame and appear before or after the old placement disappears (a dropped first-row frame sent drops to the next row,
/// VM-traced).
private struct SidebarRowFrameReader: View {
    let id: SidebarRowID
    let tracking: SidebarDragTracking

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracking.setFrame($0, of: id) }
            .onAppear { tracking.appeared(id) }
            .onDisappear { tracking.disappeared(id) }
            .accessibilityHidden(true)
    }
}

/// A row's selection fill as its own view: it reads the row's selection flag (`SceneModel.isSelected`), so a selection
/// change re-runs only the fills of the rows it touches and no row or List body (#633). Nil session: never selected.
private struct SidebarSelectionFill: View {
    let scene: SceneModel
    let session: SessionID?
    var needsAttention = false

    var body: some View {
        SidebarSelectionBackground(selected: session.map(scene.isSelected) ?? false, needsAttention: needsAttention)
    }
}

/// What animates the sidebar: the layout (order, groups, sorts), the projects shown and the collapsed groups.
private struct SidebarAnimationKey: Equatable {
    let layout: SidebarLayout
    let ids: [ProjectID]
    let collapsed: Set<GroupID>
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
    @State private var showsAddProject = false
    /// The group Add Project was asked from (its header menu): the added project is moved into it.
    @State private var addProjectGroup: GroupID?
    @State private var renaming: Session?
    @State private var renamingProject: Project?
    @State private var groupName: GroupNameRequest?
    @State private var sidebarHeight: CGFloat = 0
    /// The footer scroll area's height; a change re-reveals the selected row (the List shrinks from the bottom).
    @State private var footerHeight: CGFloat = 0
    /// The row being dragged (#304), set once the drag session runs (from `tracking.source`); nil when no sidebar drag
    /// is in flight.
    @State private var dragging: SidebarRowID?
    /// The insertion line under the pointer of the drag in flight.
    @State private var indicator: SidebarDrop.Indicator?
    /// The group header a project drag hovers (it would join that group): outlined, springs open when collapsed.
    @State private var targetGroup: GroupID?
    /// The group a project drag is in or would land in (`SidebarDrop.highlightedGroup`): outlined over its extent.
    @State private var highlightedGroup: GroupID?
    /// The drag's unobserved bookkeeping: the List's and rows' frames for the List-level drop, the drag's source row.
    @State private var tracking = SidebarDragTracking()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// No leading or trailing List inset on header and session rows: their views inset their own content
    /// (`SidebarMetrics`), so the session title lines up with the project name measured from the row's edge.
    private static let rowInsets = EdgeInsets(top: Spacing.xs, leading: 0, bottom: Spacing.xs, trailing: 0)
    /// A project header's insets: symmetric, so the selection fill (the whole row, as the List's own highlight) has even
    /// padding; the top one is also the gap between projects (with the row above's bottom inset).
    private static let headerInsets = EdgeInsets(top: Spacing.s, leading: 0, bottom: Spacing.s, trailing: 0)
    /// A group header's insets: more air above than below, so it reads as the head of what follows (macOS 27 lays the
    /// row out as if the bottom were the top too: 22pt + 8 + 8 = 38pt, hosted-measured).
    private static let groupInsets = EdgeInsets(top: Spacing.m, leading: 0, bottom: Spacing.xxs, trailing: 0)
    /// The gap between group headers stacked in one List row (`SidebarListRow.groupRun`).
    private static let stackedGroupSpacing = Spacing.xs

    /// A project header's leading padding: a group member's tile is inset from its group header's glyph; an ungrouped
    /// project's lines up with it (#304).
    static func projectLeading(grouped: Bool) -> CGFloat {
        grouped ? SidebarMetrics.memberProjectLeading : SidebarMetrics.topLevelProjectLeading
    }

    var body: some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarFooter(scene: scene, host: host, sidebarHeight: sidebarHeight, onHeightChange: { footerHeight = $0 })
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarHeight = $0 }
    }

    @ViewBuilder
    private var content: some View {
        let state = HostStateModel(host.connection)
        if state.replacesContent {
            // A remote that isn't connected: its state, never its last-known (stale) projects and sessions.
            HostStateView(connection: host.connection, style: .compact)
        } else {
            sessionList
                .safeAreaInset(edge: .top, spacing: 0) {
                    if case .hostIDConflict = state {
                        Label(state.detail(device: "Mac"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.statusWaiting)
                            .padding(Spacing.m)
                            .accessibilityIdentifier("host-id-conflict")
                    }
                }
        }
    }

    private var sessionList: some View {
        let store = host.store
        let layout = store.sidebar
        let model = SidebarModel(
            projects: store.projects, sessions: store.sidebarSessions, layout: layout,
            collapsedGroups: scene.collapsedGroupIDs
        )
        let rows = SidebarRow.rows(of: model)
        let slots = rows.map(\.slot)
        return ScrollViewReader { proxy in
        List(selection: $scene.selectedSessionID) {
            // One flat list (group headers, project headers, session rows), not nested `Section`s: a macOS sidebar List
            // puts ~16pt between sections. No `.reorderable()`/`reorderContainer`: inside `List(selection:)` it stops a
            // mouse click from selecting a row (VM-bisected, macOS 27). Rows are plain drag sources; the List is the one
            // drop target and finds the row under the pointer from the rows' frames.
            ForEach(SidebarListRow.rows(rows)) { listRow in
                switch listRow {
                case .row(let row):
                    placed(row, store: store, layout: layout)
                        .transition(.opacity)
                case .groupRun(let headers):
                    // Stacked headers share a List row (`SidebarListRow`); each stays its own drag source and frame.
                    VStack(alignment: .leading, spacing: Self.stackedGroupSpacing) {
                        ForEach(headers) { header in
                            placed(.group(header), store: store, layout: layout)
                        }
                    }
                    .listRowInsets(Self.groupInsets)
                    .selectionDisabled()
                    .accessibilityElement(children: .contain)
                    .transition(.opacity)
                }
            }
        }
        .accessibilityIdentifier("sidebar")
        .onDragSessionUpdated { drag in
            // The drag in flight is the row whose payload SwiftUI asked for; a drag that ends anywhere (dropped,
            // cancelled, released outside the List) clears it (a cancel late: the watchdog below usually first).
            switch drag.phase {
            case .initial, .active:
                if let source = tracking.source, dragging != source { dragging = source }
            case .ended, .dataTransferCompleted:
                endDrag()
            default:
                break
            }
        }
        // The drop is the List's: a drop destination on a row (any form) stops a click selecting it (VM-bisected).
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tracking.list = $0 }
        .dropDestination(for: SidebarDragPayload.self) { items, session in
            listDrop(items, at: session.location, rows: slots, layout: layout)
        }
        .onDropSessionUpdated { session in
            switch session.phase {
            case .entering, .active:
                guard let hit = tracking.hit(session.location, rows: slots) else { return clearHover() }
                hover(hit.row, fraction: hit.fraction, rows: slots, layout: layout)
            default:
                clearHover()
            }
        }
        // Drag feedback over the List, never in a row: the rows keep their layout, the line sits in the gap between
        // two rows, the outline around a group's extent (frames from `tracking`, read when the feedback changes).
        .overlay(alignment: .topLeading) {
            SidebarDragFeedback(
                indicator: indicator, highlightedGroup: highlightedGroup, targetGroup: targetGroup,
                insetLeading: insetLineLeading(rows: slots),
                frames: tracking.frames, list: tracking.list, rows: slots
            )
        }
        .animation(
            Motion.toggle(reduceMotion: reduceMotion),
            value: SidebarAnimationKey(layout: layout, ids: store.projects.map(\.id), collapsed: scene.collapsedGroupIDs)
        )
        .overlay {
            if model.items.isEmpty {
                ContentUnavailableView(
                    "No Projects", systemImage: "folder.badge.plus", description: Text("Add a folder to get started.")
                )
            }
        }
        .onChange(of: footerHeight) {
            // The List shrinks from the bottom when the footer grows: keep the selected row in view (nil anchor =
            // minimal scroll, nothing when it is already visible).
            guard let selected = scene.selectedSessionID else { return }
            let target: SidebarRowID = model.sections.first { $0.home?.id == selected }.map { .project($0.id) } ?? .session(selected)
            proxy.scrollTo(target)
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Project…") {
                        addProjectGroup = nil
                        showsAddProject = true
                    }
                    .accessibilityIdentifier("sidebar-add-project")
                    Button("Group") { groupName = GroupNameRequest(mode: .create(project: nil)) }
                        .accessibilityIdentifier("sidebar-add-group")
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .help("Add a project or a group")
                .accessibilityIdentifier("sidebar-add-menu")
            }
            ToolbarItem {
                SidebarSortMenu(scene: scene, host: host)
            }
        }
        .sheet(isPresented: $showsAddProject) {
            AddProjectSheet(host: host) { project in
                if let group = addProjectGroup { moveAdded(project.id, into: group) }
                scene.show(project: project, sessions: host.store.sessions, layout: host.store.sidebar, projects: host.store.projects)
            }
        }
        .sheet(item: newSessionProjectBinding(in: store)) { project in
            NewSessionSheet(
                project: project, host: host, providers: store.providers, accounts: store.accounts,
                globalDefaults: store.defaultAccountIDs, initialPrompt: scene.newSessionPrompt
            ) { created, prompt in
                scene.didCreate(created, prompt: prompt, from: project.id)
            }
        }
        .sheet(item: $renaming) { session in
            RenameSessionSheet(session: session, host: host)
        }
        .sheet(item: $renamingProject) { project in
            RenameProjectSheet(project: project, host: host)
        }
        .sheet(item: $groupName) { request in
            GroupNameSheet(request: request, host: host)
        }
        // The archive confirmations are the window's (`SceneModel.confirmingArchive`), presented by `RootView`.
        .reportsPresentation("sidebar-add-project", isPresented: showsAddProject)
        // A project or group removed here or by another client closes the sheet naming it.
        .onChange(of: SidebarPresentationTargets(store: store)) { _, targets in dropStalePresentations(targets) }
        .onChange(of: host.ref) { endDrag() }
        // The drag's safety net: a cancelled drag (released outside the List or the window) reports `.ended` only once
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
    }

    // MARK: Rows

    /// A row as the List (or a stacked-header run) shows it: a plain drag source with its frame reader.
    private func placed(_ row: SidebarRow, store: DaemonStore, layout: SidebarLayout) -> some View {
        rowView(row, store: store, layout: layout)
            .modifier(dragSource(row, layout: layout))
            .background { SidebarRowFrameReader(id: row.id, tracking: tracking) }
            // Its own accessibility container inside the drag source (#174): without it a drag row's frame can
            // swallow the rows after it for XCUITest and pointer-driven assistive tools.
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func rowView(_ row: SidebarRow, store: DaemonStore, layout: SidebarLayout) -> some View {
        switch row {
        case .group(let header):
            groupHeader(header, layout: layout, dragSource: dragSource(row, layout: layout))
                .listRowInsets(Self.groupInsets)
                .selectionDisabled()
                .opacity(dims(row.slot) ? 0.45 : 1)
        case .project(let section):
            headerRow(section)
                .opacity(dims(row.slot) ? 0.45 : 1)
        case .session(let sessionRow, _, let group):
            SidebarSessionRow(
                row: sessionRow, store: store, slots: host.slots, titles: host.titleReveals,
                respond: respond(to: sessionRow, store: store),
                projectLeading: Self.projectLeading(grouped: group != nil)
            )
                .listRowInsets(Self.rowInsets)
                .background(NativeSelectionSuppressor().accessibilityHidden(true))
                .listRowBackground(SidebarSelectionFill(
                    scene: scene, session: sessionRow.id, needsAttention: SidebarRowStyle.needsAttention(sessionRow.glyph)
                ))
                .tag(sessionRow.id)
                .contextMenu { rowMenu(sessionRow, store: store) }
                .opacity(dims(row.slot) ? 0.45 : 1)
        }
    }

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

    private func setGroup(_ id: GroupID, collapsed: Bool) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.state.setGroup(id, collapsed: collapsed)
        }
    }

    /// The group header's "＋" menu and context menu (same items).
    @ViewBuilder
    private func groupMenu(_ header: SidebarModel.GroupHeader) -> some View {
        Button("Add Project…") {
            addProjectGroup = header.id
            showsAddProject = true
        }
        .accessibilityIdentifier("group-menu-add-project")
        Button("New Group…") { groupName = GroupNameRequest(mode: .create(project: nil)) }
            .accessibilityIdentifier("group-menu-new-group")
        Divider()
        Button("Rename Group…") { groupName = GroupNameRequest(mode: .rename(header.id, current: header.name)) }
            .accessibilityIdentifier("group-menu-rename")
        // No confirmation: the projects stay, ungrouped, where the group was.
        Button("Delete Group") { apply([.deleteGroup(header.id)]) }
            .accessibilityIdentifier("group-menu-delete")
    }

    /// Closes Rename Project / New Group / Rename Group once the project or group it names is gone.
    private func dropStalePresentations(_ targets: SidebarPresentationTargets) {
        if let project = renamingProject, !targets.projects.contains(project.id) { renamingProject = nil }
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

    /// A drop on the List at `location` (its space) lands on the row under it. The drag session may report its end
    /// before this runs, so the dragged row comes from the payload, not `dragging`.
    private func listDrop(_ items: [SidebarDragPayload], at location: CGPoint, rows: [SidebarDrop.Slot], layout: SidebarLayout) {
        endDrag()
        guard let item = items.first, let hit = tracking.hit(location, rows: rows) else { return }
        if let clicked = SidebarDrop.slippedClick(dragging: item.id, releasedOver: hit) { return select(clicked) }
        guard let hover = SidebarDrop.hover(dragging: item.id, over: hit.row, fraction: hit.fraction, rows: rows) else { return }
        apply(SidebarDrop.ops(dragging: item.id, at: hover, rows: rows, layout: layout))
    }

    /// Selects what a click on `row` would: a session, or a project header's home (none: nothing).
    private func select(_ row: SidebarRowID) {
        switch row {
        case .session(let id): scene.selectedSessionID = id
        case .project(let id):
            if let home = host.store.projects.first(where: { $0.id == id })?.homeSessionID,
               host.store.session(home) != nil {
                scene.selectedSessionID = home
            }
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

    /// A project Add Project added (or Show It on an existing one) from a group's menu joins that group, at its end, and the group opens. The mirror may not list the new
    /// project yet, so the op is built directly (the daemon clamps the index).
    private func moveAdded(_ project: ProjectID, into group: GroupID) {
        addProjectGroup = nil
        // Open now: `scene.show(project:)` runs before the move lands, so it can't expand a group the project isn't in yet.
        setGroup(group, collapsed: false)
        let members = host.store.sidebar.entries.lazy.compactMap { entry -> SidebarGroup? in
            if case .group(let found) = entry, found.id == group { found } else { nil }
        }.first?.projectIDs ?? []
        guard !members.contains(project) else { return }
        apply([.moveProject(project, group: group, index: members.count)])
    }

    // MARK: Pieces

    /// The project header: the project's home (selectable, tagged with its session id) when it has one, else a plain
    /// header. One view chain either way, so its identity (popover, animations) survives a home appearing. The tag must be
    /// a plain `SessionID` (`headerTag`): the List ignores an `Optional<SessionID>` tag, so the home would never select.
    private func headerRow(_ section: SidebarModel.ProjectSection) -> some View {
        header(section)
            .listRowInsets(Self.headerInsets)
            .background(NativeSelectionSuppressor().accessibilityHidden(true))
            .listRowBackground(SidebarSelectionFill(scene: scene, session: section.home?.id))
            .tag(section.headerTag)
            .selectionDisabled(section.home == nil)
    }

    /// Full (the home has been used) or minimal (tile and name) by the home's `isAlive`; it sets
    /// `project-header-<name>` and `new-session-<name>` itself.
    private func header(_ section: SidebarModel.ProjectSection) -> some View {
        SidebarProjectHeader(
            section: section, store: host.store, slots: host.slots, icons: host.projectIcons, scene: scene,
            onNewSession: { scene.newSessionProject = section.id },
            respond: { respond(to: $0, store: host.store) },
            showsPopover: tintBinding(section.id),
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

    @ViewBuilder
    private func headerMenu(_ section: SidebarModel.ProjectSection) -> some View {
        let store = host.store
        let project = store.projects.first { $0.id == section.id }
        Button("New Session…") { scene.newSessionProject = section.id }
            .accessibilityIdentifier("project-menu-new-session")
        if let project {
            Button("Rename Project…") { renamingProject = project }
                .accessibilityIdentifier("project-menu-rename")
        }
        if let home = section.home, store.session(home.id) != nil {
            Button("Open Home") { openHome(of: section) }
                .accessibilityIdentifier("project-home-\(section.name)")
        }
        Divider()
        moveToGroupMenu(section.id, layout: store.sidebar)
        if let home = section.home, let session = store.session(home.id) {
            Button("Project Settings…") { openSettings(of: session, store: store) }
                .accessibilityIdentifier("project-settings-\(section.name)")
            // The home's own account (it isn't a row, so its row menu's Account isn't offered).
            if offersAccountMenu(for: session, store: store) {
                SessionAccountMenu(session: session, scene: scene, host: host)
            }
        }
        Button("Tint…") { scene.tintProject = section.id }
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
                scene.confirmingRemoveProject = RemoveProjectConfirmation(project: project, sessions: store.sessions)
            }
            .accessibilityIdentifier("project-remove-\(section.name)")
        }
    }

    @ViewBuilder
    private func headerPopover(_ section: SidebarModel.ProjectSection) -> some View {
        if let project = host.store.projects.first(where: { $0.id == section.id }) {
            TintPopover(project: project, scene: scene, host: host)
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
    private func rowMenu(_ row: SidebarModel.Row, store: DaemonStore) -> some View {
        if let session = store.session(row.id) {
            Button("Rename…") { renaming = session }
                .disabled(!RenameSessionModel.canRename(session))
                .accessibilityIdentifier("session-menu-rename")
            Button("New Session…") { scene.newSessionProject = session.projectID }
            if let agent = session.agents.first {
                Button("Open Agent in Terminal") {
                    let actions = WorkspaceActions(store: store, scene: scene)
                    Task { await actions.openAgentInTerminal(agent.id, in: session) }
                }
                .disabled(!session.canOpenAgentInTerminal(providers: store.providers))
            }
            // The path is on the host's Mac: only This Mac's can be revealed here.
            if host.ref == .local, case let .worktree(path, _, _, _) = session.workspace {
                Button("Reveal Worktree in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            if offersAccountMenu(for: session, store: store) {
                SessionAccountMenu(session: session, scene: scene, host: host)
            }
            Divider()
            // The project's home is never archived from here (it isn't a row, but be defensive).
            if store.projects.first(where: { $0.id == session.projectID })?.homeSessionID != session.id {
                // Asks only when something still runs (#836): `WorkspaceActions.requestArchive`.
                Button("Archive", role: .destructive) {
                    let actions = WorkspaceActions(store: store, scene: scene)
                    Task { await actions.requestArchive(session) }
                }
            }
        }
    }

    // MARK: Actions

    /// Selects the project's home session and opens its Home tab (nothing for a project without a home).
    private func openHome(of section: SidebarModel.ProjectSection) {
        let store = host.store
        guard let home = section.home, let session = store.session(home.id) else { return }
        let actions = WorkspaceActions(store: store, scene: scene)
        Task { await actions.openHome(in: session) }
    }

    /// The Account menu: offered when the session's provider has an account beyond System, or it is pinned to one.
    private func offersAccountMenu(for session: Session, store: DaemonStore) -> Bool {
        ProviderAccounts.accounts(for: ProviderAccounts.provider(of: session), in: store.accounts).contains { !Account.isSystem($0.id) }
            || session.accountID != nil
    }

    /// Allow / Deny for the row's pending approval: answered through the session (a request already gone counts as
    /// done); a failure shows in the window's alert. Nil when nothing the row can answer waits. `.notLoaded` (the host
    /// went reconnecting under the click) sends nothing and leaves the row as it is.
    private func respond(to row: SidebarModel.Row, store: DaemonStore) -> ((PermissionDecision) -> Void)? {
        guard let requestID = SidebarRowInputs.respondableRequest(row) else { return nil }
        let session = row.id
        return { decision in
            Task {
                do { try await store.respondToPending(session: session, requestID: requestID, decision: decision) } catch {
                    scene.errorMessage = ErrorMessage.text(for: error)
                }
            }
        }
    }

    /// Selects the home and opens its (project) Settings tab.
    private func openSettings(of session: Session, store: DaemonStore) {
        scene.selectedSessionID = session.id
        let actions = WorkspaceActions(store: store, scene: scene)
        Task { await actions.openSettings(in: session) }
    }

    private func tintBinding(_ id: ProjectID) -> Binding<Bool> {
        Binding(get: { scene.tintProject == id }, set: { if !$0 { scene.tintProject = nil } })
    }

    private func newSessionProjectBinding(in store: DaemonStore) -> Binding<Project?> {
        Binding(
            get: { project(scene.newSessionProject, in: store) },
            set: { if let project = $0 { scene.newSessionProject = project.id } else { scene.newSessionClosed() } }
        )
    }

    private func project(_ id: ProjectID?, in store: DaemonStore) -> Project? {
        id.flatMap { id in store.projects.first { $0.id == id } }
    }
}
