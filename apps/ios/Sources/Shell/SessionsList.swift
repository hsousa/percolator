import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The shown host's projects and sessions (#434), as the Mac sidebar lists them: one host at a time (the host button
/// switches), the daemon's order and groups, the same row views. A host that isn't connected shows its state instead
/// of its last-known sessions. Title = host name, subtitle = its status line.
struct SessionsList: View {
    let host: HostConnection
    let hosts: HostsStore
    /// The shown host's project image icons (its `HostScope`'s); nil while it has no scope.
    let icons: ProjectIconCache?
    @Binding var scene: ClientSceneState
    let device: String
    /// The list shows beside its detail. The shell says so: a split view's sidebar column reports a compact size class.
    let besideDetail: Bool
    /// A project header's `+` (#1083): New Session on that project.
    let newSession: (ProjectID) -> Void
    /// The row menu's Rename…, Fork… and Archive (#1084, the shell's palette).
    let menu: SessionRowMenu

    @State private var query = ""
    /// A detach awaiting the person's answer (#704), from a child row's long-press menu.
    @State private var detaching: DetachConfirmation?
    @State private var errorText: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 100 at the default text size, following the body style: the rows' tile, glyph and tree columns scale with it.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 100

    private var geometry: SidebarGeometry { .touch(scale: textScale / 100) }

    var body: some View {
        let header = HostHeaderModel(host)
        Group {
            if header.state.replacesContent {
                HostStateContent(host: host, hosts: hosts, state: header.state, device: device)
            } else {
                list(conflict: conflictText(header.state))
            }
        }
        .navigationTitle(header.name)
        .navigationSubtitle(header.status)
    }

    /// `conflict`: the duplicate-host-id warning, shown above the sessions (they stay: the host is connected).
    private func list(conflict: String?) -> some View {
        let store = host.store
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let model = SidebarModel(
            projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar,
            collapsedGroups: searching ? [] : scene.collapsedGroupIDs,
            collapsedProjects: searching ? [] : scene.collapsedProjectIDs,
            collapsedParents: searching ? [] : scene.collapsedParentIDs
        )
        let items = model.items(matching: query) { row in
            row.git?.branch ?? store.session(row.id).flatMap(SidebarRowInputs.fallbackBranch(of:))
        }
        // Flat, as the Mac sidebar (#976): group headers, project headers and session rows, no cards or separators; air
        // above a group header and above a project that follows another.
        let cards = SidebarModel.cards(items)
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
            // Messages between sessions the hop guard holds (#701): released or dropped here (the Mac shows the card in the
            // sending session's surface).
            if !store.heldMessages.isEmpty {
                Section {
                    ForEach(store.heldMessages) { message in
                        HeldMessageRow(message: message) { id, release in try await store.answerHeldMessage(id, release: release) }
                            .id(message.id)
                            .listRowInsets(EdgeInsets(top: 0, leading: Spacing.l, bottom: 0, trailing: Spacing.l))
                    }
                }
                .accessibilityIdentifier("held-messages")
            }
            ForEach(cards) { card in
                switch card {
                case .group(let group, let members):
                    // Search ignores collapse: a toggle then would change nothing visible.
                    GroupHeaderButton(header: group) { toggle(group) }
                        .disabled(searching)
                        .modifier(FlatRow(topSpace: card.id == cards.first?.id ? 0 : Spacing.m))
                        .selectionDisabled()
                    ForEach(members) { section in
                        ProjectRows(
                            section: section, store: store, icons: icons, followsAnotherProject: section.id != members.first?.id,
                            actions: rowActions, searching: searching, besideDetail: besideDetail, selected: scene.selection
                        )
                    }
                case .project(let section):
                    ProjectRows(
                        section: section, store: store, icons: icons, followsAnotherProject: card.id != cards.first?.id,
                        actions: rowActions, searching: searching, besideDetail: besideDetail, selected: scene.selection
                    )
                }
            }
        }
        .listStyle(.plain)
        // The tree's rows set their own height (`SidebarGeometry`): the List's floor would pad them apart.
        .environment(\.defaultMinListRowHeight, geometry.sessionMinHeight)
        .environment(\.sidebarGeometry, geometry)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let conflict {
                Label(conflict, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.statusWaiting)
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
                    .accessibilityIdentifier("host-id-conflict")
            }
        }
        .searchable(text: $query, prompt: Text("Search"))
        .overlay {
            if items.isEmpty {
                if searching {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView(
                        "No Projects", systemImage: "folder", description: Text("Projects added on \(host.name) show up here.")
                    )
                }
            }
        }
        .accessibilityIdentifier("sessions.list")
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

    private var rowActions: SessionRowActions {
        SessionRowActions(
            toggleProject: { id, collapsed in
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setProject(id, collapsed: collapsed) }
            },
            toggleChildren: { id, collapsed in
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setParent(id, collapsed: collapsed) }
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

    private func conflictText(_ state: HostStateModel) -> String? {
        if case .hostIDConflict = state { return state.detail(device: device) }
        return nil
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

/// A project's header row and its session rows (none while collapsed). `followsAnotherProject`: air above its header
/// sets it apart. `searching`: the search ignores collapse, so the header offers none.
private struct ProjectRows: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let icons: ProjectIconCache?
    let followsAnotherProject: Bool
    let actions: SessionRowActions
    let searching: Bool
    let besideDetail: Bool
    let selected: SceneSelection?

    var body: some View {
        // Nothing to collapse in a project without sessions (a key it kept hides nothing).
        let canCollapse = !searching && !section.rows.isEmpty
        let collapsed = canCollapse && section.isCollapsed
        // The header opens the project page (#892); the project's sessions follow it.
        ProjectHeaderRow(
            section: section, store: store, icons: icons, collapsed: collapsed,
            toggle: canCollapse ? { actions.toggleProject(section.id, !collapsed) } : nil,
            newSession: { actions.newSession(section.id) }
        )
            .modifier(
                FlatRow(
                    besideDetail: besideDetail, selected: selected == .project(section.id),
                    topSpace: followsAnotherProject ? Spacing.m : 0
                )
            )
        ForEach(collapsed ? [] : section.visibleRows) { row in
            SessionRow(row: row, section: section, store: store, actions: actions)
                .tag(SceneSelection.session(row.id))
                .modifier(FlatRow(besideDetail: besideDetail, selected: selected == .session(row.id)))
        }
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

/// A project's header row: selecting it shows the project page (#892).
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
            tint: ProjectTint.shown(project?.settings), rollup: section.rollup, collapsed: collapsed,
            showsTrunk: !collapsed && !section.rows.isEmpty, selected: false, hovering: false,
            leadingPadding: geometry.projectLeading, onNewSession: newSession, onToggleCollapse: toggle
        )
        .tag(SceneSelection.project(section.id))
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
    let requestDetach: (DetachConfirmation) -> Void
    let newSession: (ProjectID) -> Void
    let revokePlan: (SessionID) -> Void
    let menu: SessionRowMenu
}

/// A session row's long-press items that reach the palette (#1084, as the Mac sidebar's): Rename… and Fork… open it on
/// their page (Fork… per the cheap `mayFork`: no transcript built in a row's body), Archive runs directly (refused with the daemon's reason when work runs).
struct SessionRowMenu {
    let rename: @MainActor (SessionID) -> Void
    let mayFork: @MainActor (Session) -> Bool
    let fork: @MainActor (SessionID) -> Void
    let archive: @MainActor (SessionID) -> Void
}

/// A session row: its own view so only it follows its session's account and provider. The long-press menu holds the
/// hierarchy's items (#704): a parent's Collapse/Expand Children and spawn budget, a child's Detach.
private struct SessionRow: View {
    let row: SidebarModel.Row
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let actions: SessionRowActions
    @Environment(\.sidebarGeometry) private var geometry
    /// The row's width, so the long-press preview matches it.
    @State private var width: CGFloat?

    var body: some View {
        let session = store.session(row.id)
        let leading = geometry.projectLeading
        let content = SidebarRowInputs.content(
            for: row, session: session, account: session.flatMap { rowAccount($0, store: store) }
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
            toggleChildren: { actions.toggleChildren(row.id, !row.childrenCollapsed) }
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contextMenu {
            menuItems(session)
        } preview: {
            // The lifted cell would carry the tree lines cut at the row's edges and the list's selection wash: the
            // preview is the row alone, its glyph at the project's leading edge.
            SidebarSessionRowView(
                content: content, providerBadge: badge,
                leadingInset: leading + geometry.glyph + geometry.titleGap
            )
            .frame(width: width)
            .background(Color(uiColor: .systemBackground))
        }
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
