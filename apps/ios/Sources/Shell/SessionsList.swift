import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The shown host's projects and sessions (#434), as the Mac sidebar lists them: one host at a time (the host button
/// switches), the daemon's order and groups, the same row views. A host that isn't connected shows its state instead
/// of its sessions, unless it dials back in after this scene showed them (they stay, live again once it connects).
/// Title = host name, subtitle = its status line.
struct SessionsList: View {
    let host: HostConnection
    let hosts: HostsStore
    /// The shown host's project image icons (its `HostScope`'s); nil while it has no scope.
    let icons: ProjectIconCache?
    @Binding var scene: ClientSceneState
    let device: String
    /// The list shows beside its detail. The shell says so: a split view's sidebar column reports a compact size class.
    let besideDetail: Bool
    /// The host's state replaces its sessions (the shell's rule: a host dialling back in keeps the list it showed).
    let showsState: Bool
    /// A project header's `+` (#1083): New Session on that project.
    let newSession: (ProjectID) -> Void
    /// The row menu's Rename…, Fork… and Archive (#1084, the shell's palette).
    let menu: SessionRowMenu
    /// A group header's Add Project… (#509): the palette's Add Project page, joining that group.
    let addProject: (GroupID) -> Void
    /// The scene's space sheets (#1582, presented by the shell).
    let spaces: SpacePrompts
    /// What couldn't be removed without a question: the shell's alert.
    let showError: @MainActor (String) -> Void

    /// The spaces' lists on their track: a swipe moves it.
    @State private var pager = SpacePagerModel()
    @State private var query = ""
    /// A detach awaiting the person's answer (#704), from a child row's long-press menu.
    @State private var detaching: DetachConfirmation?
    @State private var errorText: String?
    /// New Group / Rename Group (#509).
    @State private var groupName: GroupNameRequest?
    /// A refused `sidebar.apply` (#509).
    @State private var organizeError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 100 at the default text size, following the body style: the rows' tile, glyph and tree columns scale with it.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 100

    private var geometry: SidebarGeometry { .touch(scale: textScale / 100) }

    var body: some View {
        let header = HostHeaderModel(host)
        Group {
            if showsState {
                HostStateContent(host: host, hosts: hosts, state: header.state, device: device)
            } else {
                list(state: header.state)
            }
        }
        .navigationTitle(header.name)
        .navigationSubtitle(header.status)
        // A large title is drawn inside one of the Lists: it would slide away with it.
        .navigationBarTitleDisplayMode(hasSpaces && !showsState ? .inline : .automatic)
    }

    /// More than one: chips, a List each, swipes between them (#1582).
    private var hasSpaces: Bool { host.store.supportsSpaces && host.store.sidebar.spaces.count > 1 }

    /// `state`: a duplicate host id is a notice above the sessions (they stay: the host is connected).
    private func list(state: HostStateModel) -> some View {
        let store = host.store
        let layout = store.sidebar
        // #1582: one space at a time, search included (the palette searches every space).
        let space = scene.shownSpace(in: layout)
        let order = layout.spaces.map(\.id)
        // #1515: the host couldn't load its projects.
        let problem = store.databaseProblem.map { DatabaseProblemPresentation($0, hostName: host.name) }
        // Spawn plans take the empty list's place: then it is a notice above them.
        let placement = problem?.placement(hasProjects: !store.projects.isEmpty, hasGroups: !layout.entries.isEmpty || !store.pendingSpawnPlans.isEmpty)
        let pages = SpacePager(model: pager, space: space, order: order, landing: { spaces.landing }, page: { page in
            self.page(page, isShown: page == space, store: store, problem: placement == .emptyState ? problem : nil)
        })
        .gesture(SpacePan(isEnabled: hasSpaces) { pan in
            pager.pan(
                pan, in: order, reduceMotion: reduceMotion, chose: { spaces.willLand(on: $0) },
                landed: { spaces.land(in: store, scene: &scene, restoring: besideDetail) })
        })
        .onChange(of: space) { spaces.shows(space) }
        return organizing(pages, store: store, space: space)
        // In place with spaces, as the title: it would come and go with the List's own scrolling.
        .searchable(
            text: $query, placement: hasSpaces ? .navigationBarDrawer(displayMode: .always) : .automatic, prompt: Text("Search"))
        // The sidebar's, not one space's: a switch leaves them in place.
        // A bar: the rows fade under it as under the navigation bar.
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                chips(store: store, layout: layout, shown: space)
                NoticeStack(notices(state: state, problem: placement == .notice ? problem : nil), insets: Self.noticeInsets)
            }
            .noticeSpace()
        }
        .confirmationDialog(
            detaching?.title ?? "", isPresented: Binding(get: { detaching != nil }, set: { if !$0 { detaching = nil } }),
            titleVisibility: .visible, presenting: detaching
        ) { confirmation in
            Button("Detach", role: .destructive) { detach(confirmation, store: store) }
                .accessibilityIdentifier("detach-confirm")
            Button("Cancel", role: .cancel) { detaching = nil }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .alert("Couldn't Detach", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    /// One space's list. What outlives a switch is on the pager (`list`). `problem` replaces an empty one.
    private func page(_ space: SpaceID?, isShown: Bool, store: DaemonStore, problem: DatabaseProblemPresentation?) -> some View {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let layout = store.sidebar
        let model = SidebarModel(
            projects: store.projects, sessions: store.sidebarSessions, layout: layout,
            collapsedGroups: searching ? [] : scene.collapsedGroupIDs,
            collapsedProjects: searching ? [] : scene.collapsedProjectIDs,
            collapsedParents: searching ? [] : scene.collapsedParentIDs, landingApprovals: store.landingApprovals, space: space
        )
        let items = model.items(matching: query) { row in
            row.git?.branch ?? store.session(row.id).flatMap(SidebarRowInputs.fallbackBranch(of:))
        }
        // Flat, as the Mac sidebar (#976): group headers, project headers and session rows, no cards or separators; air
        // above a group header and above a project that follows another. ONE ForEach (#509): the List's own long-press
        // reorder (`onMove`) moves a row among all of them, mapped to the daemon's order by `SidebarDrop`.
        let rows = SidebarRow.rows(of: items)
        let sections = Dictionary(
            items.compactMap { item in if case .project(let section) = item { (section.id, section) } else { nil } },
            uniquingKeysWith: { first, _ in first })
        let drag = SidebarRowDrag(layout: layout, rows: rows.map(\.slot), enabled: !searching, organize: organize(store))
        return List(selection: $scene.selection) {
            // Agents' plans to start child sessions (#1069): the person answers here, oldest first (the Mac shows the card
            // in the asking session's surface).
            if !store.pendingSpawnPlans.isEmpty {
                Section {
                    ForEach(store.pendingSpawnPlans) { pending in
                        SpawnApprovalRow(pending: pending) { pending, answer in try await store.answerSpawnPlan(pending, answer) }
                            .id(pending.cardKey)
                            .listRowInsets(EdgeInsets(top: 0, leading: Spacing.l, bottom: 0, trailing: Spacing.l))
                    }
                }
                .accessibilityIdentifier("spawn-approvals")
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                listRow(row, previous: index > 0 ? rows[index - 1] : nil, sections: sections, store: store, drag: drag, searching: searching)
            }
            .onMove { from, to in move(from, to: to, rows: rows, layout: layout, store: store) }
        }
        .listStyle(.plain)
        .background { BarScrollView(isShown: isShown && hasSpaces) }
        // The tree's rows set their own height (`SidebarGeometry`): the List's floor would pad them apart.
        .environment(\.defaultMinListRowHeight, geometry.sessionMinHeight)
        .environment(\.sidebarGeometry, geometry)
        .overlay {
            // Never over the host's spawn plans: they show in every space, an empty one too.
            if items.isEmpty, store.pendingSpawnPlans.isEmpty {
                if searching {
                    ContentUnavailableView.search(text: query)
                        .emptyStateFill()
                } else if let problem {
                    DatabaseProblemEmptyState(problem)
                } else {
                    // With several spaces only this one is known to be empty.
                    let name = layout.spaces.count > 1 ? layout.spaces.first { $0.id == space }?.name : nil
                    ContentUnavailableView(
                        name.map { "No Projects in “\($0)”" } ?? "No Projects", systemImage: "folder", description: name == nil
                            ? Text("Projects added on \(host.name) show up here.") : Text("Projects you add or move here show up here.")
                    )
                    .emptyStateFill()
                }
            }
        }
        .accessibilityIdentifier("sessions.list")
    }

    /// The host's spaces (#1582); nothing with one, or from an older daemon.
    @ViewBuilder
    private func chips(store: DaemonStore, layout: SidebarLayout, shown: SpaceID?) -> some View {
        if hasSpaces {
            SpaceChips(
                host: host, shown: shown, layout: layout, spaces: spaces,
                // On its own the list stays up: a selection would cover it with its detail.
                show: { spaces.show($0, in: store, scene: &scene, restoring: besideDetail) },
                create: { spaces.sheet = .form(SpaceFormRequest(mode: .create)) },
                edit: { spaces.sheet = .form(SpaceFormRequest(mode: .edit($0))) },
                remove: { spaces.requestRemove($0, in: store, showError: showError) },
                apply: organize(store).apply)
        }
    }

    /// The rows start right below the card: air on both sides of it.
    private static let noticeInsets = EdgeInsets(top: Spacing.s, leading: Spacing.l, bottom: Spacing.s, trailing: Spacing.l)

    private var rowActions: SessionRowActions {
        SessionRowActions(
            toggleProject: { id, collapsed in
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setProject(id, collapsed: collapsed) }
            },
            toggleChildren: { id, collapsed in
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setParent(id, collapsed: collapsed) }
            },
            openSession: { id in
                if let session = host.store.session(id) {
                    scene.expandGroup(containing: session, in: host.store.sidebar, projects: host.store.projects)
                }
                scene.selectedSession = id
            },
            requestDetach: { detaching = $0 },
            newSession: newSession,
            revokePlan: { id in
                Task {
                    do { try await host.store.revokeSpawnPlan(sessionID: id) } catch { errorText = ErrorMessage.text(for: error) }
                }
            },
            menu: menu
        )
    }

    /// Clears the question first (the dialog closes at once, can't be answered twice).
    private func detach(_ confirmation: DetachConfirmation, store: DaemonStore) {
        detaching = nil
        Task {
            do { try await store.detachSession(confirmation) } catch { errorText = ErrorMessage.text(for: error) }
        }
    }

    /// The host's notices (#1541). None while its state replaces the list: they go with it.
    private func notices(state: HostStateModel, problem: DatabaseProblemPresentation?) -> [NoticeItem] {
        [
            state.conflictNotice(host: host.ref, device: device),
            problem?.notice(host: host.ref),
            // The host waits to restart and holds new prompts (#1248): read-only here (a paired device can't stop it).
            DaemonRestartPresentation.holdingNotice(host.store.drain, hostName: host.name, host: host.ref),
        ].compactMap { $0.map { NoticeItem($0) } }
    }

    /// The list's organizing layer (#509): the sort menu, the group sheet and its alert.
    private func organizing(_ list: some View, store: DaemonStore, space: SpaceID?) -> some View {
        list
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SidebarSortMenu(store: store, apply: organize(store).apply)
            }
        }
        .sheet(item: $groupName) { request in
            GroupNameSheet(request: request, store: store, space: space)
        }
        // A group (rename) or project (create) gone here or elsewhere closes the sheet naming it.
        .onChange(of: SidebarPresenceKey(store: store)) { _, key in
            if let request = groupName, request.isStale(groups: key.groups, projects: key.projects) { groupName = nil }
        }
        .alert(
            "Couldn't Change the List", isPresented: Binding(get: { organizeError != nil }, set: { if !$0 { organizeError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(organizeError ?? "")
        }
    }

    /// The organizing controls' actions (#509): one `sidebar.apply` at a time (`applySidebar` chains them), a refusal in
    /// the list's alert.
    private func organize(_ store: DaemonStore) -> SidebarOrganizeActions {
        SidebarOrganizeActions(
            apply: { ops in
                guard !ops.isEmpty else { return }
                Task {
                    do { _ = try await store.applySidebar(ops) } catch { organizeError = ErrorMessage.text(for: error) }
                }
            },
            nameGroup: { groupName = $0 },
            addProject: addProject
        )
    }

    /// One row of the flat list (#976, #509): a group header, a project header or a session row, each with its long-press
    /// menu and Move Up / Move Down; only rows whose kind can move under the sort (and not while searching) drag.
    @ViewBuilder
    private func listRow(
        _ row: SidebarRow, previous: SidebarRow?, sections: [ProjectID: SidebarModel.ProjectSection], store: DaemonStore,
        drag: SidebarRowDrag, searching: Bool
    ) -> some View {
        switch row {
        case .group(let group):
            // Search ignores collapse: a toggle then would change nothing visible.
            GroupHeaderButton(header: group) { toggle(group) }
                .disabled(searching)
                .contextMenu {
                    GroupMenuItems(header: group, layout: drag.layout, actions: drag.organize)
                    DragDisabledNote(kind: .group, layout: drag.layout)
                }
                .modifier(SidebarRowMoving(id: row.id, drag: drag))
                .modifier(FlatRow(topSpace: previous == nil ? 0 : Spacing.m))
                .selectionDisabled()
        case .project(let section):
            ProjectHeaderItem(
                section: section, store: store, icons: icons, actions: rowActions, drag: drag, searching: searching,
                besideDetail: besideDetail, selected: scene.selection,
                // Air above a project that follows another (or another group's rows); none right under its own header.
                topSpace: previous.map { if case .group(let header) = $0, header.id == section.group?.id { 0 } else { Spacing.m } } ?? 0
            )
        case .session(let sessionRow, let project, _, _, _):
            if let section = sections[project] {
                SessionRow(row: sessionRow, section: section, store: store, actions: rowActions, drag: drag)
                    .tag(SceneSelection.session(sessionRow.id))
                    .modifier(SidebarRowMoving(id: row.id, drag: drag))
                    .modifier(FlatRow(besideDetail: besideDetail, selected: scene.selection == .session(sessionRow.id)))
            }
        }
    }

    /// The List's reorder (#509, group and project headers only): row `from` dropped before row `to` (the end past the
    /// last) sends `SidebarDrop`'s ops (none for a move the rules ignore); the list shows the daemon's order once its
    /// `sidebar` event lands.
    private func move(
        _ from: IndexSet, to: Int, rows: [SidebarRow], layout: SidebarLayout, store: DaemonStore
    ) {
        guard let index = from.first, rows.indices.contains(index) else { return }
        let before = to < rows.count ? rows[to].id : nil
        organize(store).apply(SidebarDrop.ops(dragging: rows[index].id, at: .before(before), rows: rows.map(\.slot), layout: layout))
    }

    private func toggle(_ group: SidebarModel.GroupHeader) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.setGroup(group.id, collapsed: !group.isCollapsed)
        }
    }
}

/// A group's header, as the Mac's (#976): a quiet semibold label with its chevron after the name, and while collapsed
/// the waiting sessions inside. Tap toggles.
private struct GroupHeaderButton: View {
    let header: SidebarModel.GroupHeader
    let toggle: () -> Void
    @Environment(\.sidebarGeometry) private var geometry

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Spacing.s) {
                Text(header.name).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .rotationEffect(.degrees(header.isCollapsed ? 0 : 90))
                Spacer(minLength: Spacing.s)
                if header.isCollapsed, header.attentionCount > 0 {
                    Text(verbatim: "\(header.attentionCount)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, Spacing.s)
                        .background(.statusWaiting, in: Capsule())
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, geometry.projectLeading)
            .padding(.trailing, geometry.headerTrailingPadding)
            .frame(maxWidth: .infinity, minHeight: geometry.sessionMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityLabel(groupLabel)
        .accessibilityValue(header.isCollapsed ? "collapsed" : "expanded")
        .accessibilityIdentifier("group-header-\(header.name)")
    }

    private var groupLabel: String {
        guard header.isCollapsed, header.attentionCount > 0 else { return header.name }
        return header.attentionCount == 1
            ? String(localized: "\(header.name), 1 waiting") : String(localized: "\(header.name), \(header.attentionCount) waiting")
    }
}

/// A project's header row (#892: it opens the project page) with its long-press menu (#509): New Session, Move to Group ▸.
/// `searching`: the search ignores collapse, so the header offers none.
private struct ProjectHeaderItem: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let icons: ProjectIconCache?
    let actions: SessionRowActions
    let drag: SidebarRowDrag
    let searching: Bool
    let besideDetail: Bool
    let selected: SceneSelection?
    /// Air above the header, outside its selection wash.
    let topSpace: CGFloat

    var body: some View {
        // Nothing to collapse in a project without sessions (a key it kept hides nothing).
        let canCollapse = !searching && !section.rows.isEmpty
        let collapsed = canCollapse && section.isCollapsed
        ProjectHeaderRow(
            section: section, store: store, icons: icons, collapsed: collapsed,
            toggle: canCollapse ? { actions.toggleProject(section.id, !collapsed) } : nil,
            newSession: { actions.newSession(section.id) }
        )
            .contextMenu {
                Button("New Session", systemImage: "square.and.pencil") { actions.newSession(section.id) }
                    .accessibilityIdentifier("project-menu-new-session")
                MoveToGroupItems(project: section.id, layout: drag.layout, actions: drag.organize)
                MoveToSpaceItems(row: .project(section.id), layout: drag.layout, actions: drag.organize)
                DragDisabledNote(kind: .project, layout: drag.layout)
                Button("Project Settings…", systemImage: "gearshape") { actions.menu.projectSettings(section.id) }
                    .accessibilityIdentifier("project-menu-settings")
                if let project = store.project(section.id), store.canSetUp(project) {
                    Button("Set Up Project…", systemImage: "wand.and.stars") { actions.menu.setUpProject(section.id) }
                        .accessibilityIdentifier("project-menu-set-up")
                }
                Divider()
                Button("Remove Project…", systemImage: "trash", role: .destructive) { actions.menu.removeProject(section.id) }
                    .accessibilityIdentifier("project-menu-remove")
            }
            .modifier(SidebarRowMoving(id: .project(section.id), drag: drag))
            .modifier(FlatRow(besideDetail: besideDetail, selected: selected == .project(section.id), topSpace: topSpace))
    }
}

/// A row of the flat list: it fills its cell (the rows pad themselves, so the trunk runs unbroken from one to the next)
/// with no separator. Beside the detail the row draws its own background, so the selected one shows the Mac's inset
/// rounded wash in place of the system's highlight.
private struct FlatRow: ViewModifier {
    var besideDetail = false
    var selected = false
    /// Air above the row's content, outside its selection wash.
    var topSpace: CGFloat = 0
    @Environment(\.sidebarGeometry) private var geometry

    /// The wash is the row's own background: a `listRowBackground` is not redrawn when only its input changes, so the
    /// first selected row kept the wash. The clear row background stays constant and hides the system highlight.
    func body(content: Content) -> some View {
        content
            .padding(.top, topSpace)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if besideDetail {
                    SidebarSelectionBackground(selected: selected)
                        .padding(.top, topSpace)
                        .padding(.vertical, Spacing.xxs)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(besideDetail ? Color.clear : nil)
    }
}

/// A project's header row: selecting it shows the project's workspace (#1636), or its page without one.
private struct ProjectHeaderRow: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let icons: ProjectIconCache?
    let collapsed: Bool
    let toggle: (() -> Void)?
    let newSession: () -> Void
    @Environment(\.sidebarGeometry) private var geometry
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let project = store.projects.first { $0.id == section.id }
        let icon = ProjectIcon(resolved: project?.settings?.effectiveIcon)
        SidebarProjectHeaderView(
            projectName: section.name, icon: icon, iconImage: iconImage(for: icon),
            tint: ProjectTint.shown(project?.settings), workspace: workspace, rollup: section.rollup, collapsed: collapsed,
            showsTrunk: !collapsed && !section.rows.isEmpty, selected: false, hovering: false,
            leadingPadding: geometry.projectLeading, onNewSession: newSession, onToggleCollapse: toggle
        )
        .tag(SceneSelection.project(section.id))
    }

    /// The project's workspace, whose state the row shows (#1636); nil without one.
    private var workspace: SidebarRowContent? {
        section.workspace.map { SidebarRowInputs.content(for: $0, session: store.session($0.id), landing: store.queuedLanding(of: $0.id)) }
    }

    /// The project's own image for the tile, at the size the scaled tile needs; nil while loading, refused or not an image.
    private func iconImage(for icon: PercolatorUI.ProjectIcon) -> ProjectTileImage? {
        guard case .image(let token) = icon else { return nil }
        let pixels = ProjectTileImage.pixels(tile: geometry.tile, displayScale: displayScale)
        return icons?.image(for: section.id, token: token, pixels: pixels).map {
            ProjectTileImage(project: section.id, data: $0, pixels: pixels)
        }
    }
}

/// What the rows' controls do (#704): the list owns the state they change.
private struct SessionRowActions {
    let toggleProject: (ProjectID, Bool) -> Void
    let toggleChildren: (SessionID, Bool) -> Void
    /// A row's ↗: its parent in another project.
    let openSession: (SessionID) -> Void
    let requestDetach: (DetachConfirmation) -> Void
    let newSession: (ProjectID) -> Void
    let revokePlan: (SessionID) -> Void
    let menu: SessionRowMenu
}

/// A session row's long-press items that reach the palette's actions (#1084, as the Mac sidebar's): Rename… and Fork…
/// open it on their page (Fork… per the cheap `mayFork`: no transcript built in a row's body); Stop (#439, while an agent
/// works) and Archive run directly (Archive asks only when work runs or changes are left). A project header's Remove
/// Project… asks first (#439); its Project Settings… opens the project's settings page (#1099), Set Up Project… its setup chat (#1383).
struct SessionRowMenu {
    let rename: @MainActor (SessionID) -> Void
    let mayFork: @MainActor (Session) -> Bool
    let fork: @MainActor (SessionID) -> Void
    let stop: @MainActor (SessionID) -> Void
    let archive: @MainActor (SessionID) -> Void
    let removeProject: @MainActor (ProjectID) -> Void
    let projectSettings: @MainActor (ProjectID) -> Void
    let setUpProject: @MainActor (ProjectID) -> Void
}

/// A session row: its own view so only it follows its session's account and provider. The long-press menu holds the
/// hierarchy's items (#704): a parent's Collapse/Expand Children and spawn budget, a child's Detach.
private struct SessionRow: View {
    let row: SidebarModel.Row
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let actions: SessionRowActions
    let drag: SidebarRowDrag
    @Environment(\.sidebarGeometry) private var geometry
    /// The row's width, so the long-press preview matches it.
    @State private var width: CGFloat?

    var body: some View {
        let session = store.session(row.id)
        let leading = geometry.projectLeading
        let content = SidebarRowInputs.content(
            for: row, session: session, account: session.flatMap { rowAccount($0, store: store) },
            landing: store.queuedLanding(of: row.id)
        )
        let badge = rowProviderBadge(session, store: store)
        SidebarSessionRowView(
            content: content,
            providerBadge: badge,
            leadingInset: row.isNested
                ? geometry.childTextInset(projectLeading: leading) : geometry.sessionTextInset(projectLeading: leading),
            tree: SidebarTreePosition(
                projectLeading: leading, isLast: section.isLast(row), nesting: SidebarTreeNesting(row: row, in: section)
            ),
            rowID: "session-row-\(row.name)",
            toggleChildren: { actions.toggleChildren(row.id, !row.childrenCollapsed) },
            openParent: actions.openSession
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contextMenu {
            menuItems(session)
            SessionMoveItems(id: row.id, drag: drag)
            DragDisabledNote(kind: .session, layout: drag.layout)
        } preview: {
            lifted(content: content, badge: badge)
        }
    }

    /// The lifted cell would carry the tree lines cut at the row's edges and the list's selection wash: the preview is
    /// the row alone, its glyph at the project's leading edge.
    private func lifted(content: SidebarRowContent, badge: ProviderBadge.Label?) -> some View {
        SidebarSessionRowView(
            content: content, providerBadge: badge,
            leadingInset: geometry.projectLeading + geometry.glyph + geometry.titleGap
        )
        .frame(width: width)
        .background(Color(uiColor: .systemBackground))
    }

    @ViewBuilder
    private func menuItems(_ session: Session?) -> some View {
        if let session, session.status != .archived {
            Button("Rename…", systemImage: "pencil") { actions.menu.rename(row.id) }
                .disabled(!RenameSessionModel.canRename(session))
                .accessibilityIdentifier("session-menu-rename")
            if actions.menu.mayFork(session) {
                Button("Fork…", systemImage: "arrow.triangle.branch") { actions.menu.fork(row.id) }
                    .accessibilityIdentifier("session-menu-fork")
            }
        }
        if row.children != nil {
            Button(row.childrenCollapsed ? "Expand Children" : "Collapse Children") {
                actions.toggleChildren(row.id, !row.childrenCollapsed)
            }
        }
        if let plan = row.plan {
            Text(plan.menuLabel)
            Button("End Session Plan") { actions.revokePlan(row.id) }
        }
        if let parent = row.parentName {
            Button(DetachConfirmation.menuTitle(parent: parent)) {
                let confirmation = DetachConfirmation.forMenu(row: row, in: section, layout: store.sidebar)
                    ?? DetachConfirmation(child: row.id, childName: row.name, parentName: parent)
                actions.requestDetach(confirmation)
            }
            .accessibilityIdentifier("session-menu-detach")
        }
        if let session, session.status != .archived {
            Divider()
            if SessionControls.canStop(session) {
                Button("Stop", systemImage: "stop.circle") { actions.menu.stop(row.id) }
                    .accessibilityIdentifier("session-menu-stop")
            }
            Button("Archive", systemImage: "archivebox", role: .destructive) { actions.menu.archive(row.id) }
                .accessibilityIdentifier("session-menu-archive")
        }
    }
}

/// The account a row names: nil when it is the effective default.
@MainActor
private func rowAccount(_ session: Session, store: DaemonStore) -> SidebarAccountBadge? {
    SidebarRowInputs.account(
        for: session, projectDefault: store.projects.first { $0.id == session.projectID }?.defaultAccountID,
        globalDefaults: store.defaultAccountIDs, accounts: store.accounts
    ) { ProviderDisplay.name(for: store.providerInfo(for: $0)) }
}

/// The provider a row names under the default badge mode (iOS has no setting for it yet).
@MainActor
private func rowProviderBadge(_ session: Session?, store: DaemonStore) -> ProviderBadge.Label? {
    guard ProviderBadge.isShown(registeredProviders: store.providers.count), let session else { return nil }
    let project = store.projects.first { $0.id == session.projectID }
    guard let provider = ProviderBadge.provider(
        for: session, project: project, providers: store.providers, mode: .default) else { return nil }
    return ProviderBadge.label(for: provider, info: store.providerInfo(for: provider))
}
