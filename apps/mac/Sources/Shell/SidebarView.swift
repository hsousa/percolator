import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A session row in its own view: its account and provider read the session, so only this row follows that session's
/// changes and the list (built from `sidebarSessions`) isn't re-run by them. The row's id (`session-row-<name>`) is set
/// by `SidebarSessionRowView` on its text block; never on this wrapper. Its queue chip reads the host's `SlotQueue`
/// here too (#192).
private struct SidebarSessionRow: View {
    let row: SidebarModel.Row
    let store: DaemonStore
    let slots: SlotQueue
    let respond: ((PermissionDecision) -> Void)?
    @AppStorage(ProviderBadgeMode.storageKey) private var providerBadgeMode = ProviderBadgeMode.default.rawValue

    var body: some View {
        let session = store.session(row.id)
        SidebarSessionRowView(
            content: SidebarRowInputs.content(
                for: row, session: session, account: session.flatMap { sidebarAccount(for: $0, store: store) },
                slot: slots.status(for: row.id)
            ),
            providerBadge: providerBadge(for: session, store: store, modeRaw: providerBadgeMode),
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
    let selected: Bool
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
            selected: selected,
            hovering: hover.isHovering(section.id),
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

/// What animates the project list: the order of the projects and whether they are grouped.
private struct GroupingAnimationKey: Equatable {
    let ids: [ProjectID]
    let grouped: Bool
    let collapsed: Set<String>
}

struct SidebarView: View {
    @Bindable var scene: SceneModel
    let host: HostScope
    @State private var showsAddProject = false
    @State private var renaming: Session?
    @State private var sidebarHeight: CGFloat = 0
    /// The footer scroll area's height; a change re-reveals the selected row (the List shrinks from the bottom).
    @State private var footerHeight: CGFloat = 0
    /// The grouping just chosen and not yet confirmed by the daemon's `projects.order` event, so the toggle shows the
    /// choice at once instead of snapping back until the event arrives.
    @State private var pendingGrouping: ProjectGrouping?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// No leading or trailing List inset on header and session rows: their views inset their own content
    /// (`SidebarMetrics`), so the session title lines up with the project name measured from the row's edge.
    private static let rowInsets = EdgeInsets(top: Spacing.xs, leading: 0, bottom: Spacing.xs, trailing: 0)
    /// A project header's insets: symmetric, so the selection fill (the whole row, as the List's own highlight) has even
    /// padding; the top one is also the gap between projects (with the row above's bottom inset).
    private static let headerInsets = EdgeInsets(top: Spacing.s, leading: 0, bottom: Spacing.s, trailing: 0)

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
                        Label(state.detail, systemImage: "exclamationmark.triangle.fill")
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
        let model = SidebarModel(
            projects: store.projects, sessions: store.sidebarSessions,
            filter: scene.state.sidebarFilter,
            groupByParent: store.projectGrouping.groupByParent, collapsedGroups: scene.state.collapsedParentPaths
        )
        return ScrollViewReader { proxy in
        List(selection: $scene.selectedSessionID) {
            // A collapsed group lists only its header; the sections of its other projects have nothing to show.
            ForEach(model.sections.filter { !$0.isCollapsed || $0.groupHeader != nil }) { section in
                // Not a `Section`: a macOS sidebar List puts ~16pt between sections, twice the tile-to-name gap.
                // The header's top inset spaces the projects instead (`headerInsets`).
                Group {
                    if let folder = section.groupHeader, let parentPath = section.groupParentPath {
                        groupHeader(folder, parentPath: parentPath, isCollapsed: section.isCollapsed)
                            .selectionDisabled()
                            .transition(.opacity)
                    }
                    if !section.isCollapsed {
                        headerRow(section)
                            .transition(.opacity)
                        ForEach(section.rows) { row in
                            SidebarSessionRow(
                                row: row, store: store, slots: host.slots,
                                respond: respond(to: row, store: store)
                            )
                            .listRowInsets(Self.rowInsets)
                            .background(NativeSelectionSuppressor().accessibilityHidden(true))
                            .listRowBackground(SidebarSelectionBackground(
                                selected: scene.selectedSessionID == row.id, needsAttention: SidebarRowStyle.needsAttention(row.glyph)
                            ))
                            .tag(row.id)
                            .contextMenu { rowMenu(row, store: store) }
                            .transition(.opacity)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("sidebar")
        .animation(
            Motion.toggle(reduceMotion: reduceMotion),
            value: GroupingAnimationKey(
                ids: store.projects.map(\.id), grouped: store.projectGrouping.groupByParent, collapsed: scene.state.collapsedGroups
            )
        )
        .searchable(text: $scene.state.sidebarFilter, placement: .sidebar, prompt: "Filter")
        .overlay {
            if model.sections.isEmpty {
                ContentUnavailableView(
                    scene.state.sidebarFilter.isEmpty ? "No Projects" : "No Matches",
                    systemImage: scene.state.sidebarFilter.isEmpty ? "folder.badge.plus" : "magnifyingglass",
                    description: Text(
                        scene.state.sidebarFilter.isEmpty ? "Add a folder to get started." : "Try another filter."
                    )
                )
            }
        }
        .onChange(of: footerHeight) {
            // The List shrinks from the bottom when the footer grows: keep the selected row in view (nil anchor =
            // minimal scroll, nothing when it is already visible).
            guard let selected = scene.selectedSessionID else { return }
            let target: AnyHashable = model.sections.first { $0.home?.id == selected }.map { AnyHashable($0.id) } ?? AnyHashable(selected)
            proxy.scrollTo(target)
        }
        .toolbar {
            ToolbarItem { groupToggle(store: store) }
            ToolbarItem {
                Button("Add Project", systemImage: "folder.badge.plus") { showsAddProject = true }
                    .help("Add a project folder")
                    .accessibilityIdentifier("add-project")
            }
        }
        .sheet(isPresented: $showsAddProject) {
            AddProjectSheet(host: host) { project in
                scene.show(project: project, sessions: host.store.sessions, projects: host.store.projects)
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
        // The archive confirmations are the window's (`SceneModel.confirmingArchive`), presented by `RootView`.
        .reportsPresentation("sidebar-add-project", isPresented: showsAddProject)
        }
    }

    // MARK: Pieces

    private func groupToggle(store: DaemonStore) -> some View {
        let binding = Binding<Bool>(
            get: { (pendingGrouping ?? store.projectGrouping).groupByParent },
            set: { applyGrouping(ProjectGrouping(groupByParent: $0), store: store) }
        )
        return Toggle("Group by Folder", systemImage: "folder", isOn: binding)
            .help("Group projects by their parent folder")
            .accessibilityIdentifier("group-by-folder")
            .onChange(of: store.projectGrouping) { _, new in
                if pendingGrouping == new { pendingGrouping = nil }
            }
            .onChange(of: host.ref) { pendingGrouping = nil }
    }

    private func applyGrouping(_ grouping: ProjectGrouping, store: DaemonStore) {
        pendingGrouping = grouping
        Task {
            var failed = false
            do { _ = try await store.setProjectGrouping(grouping) } catch {
                failed = true
                scene.errorMessage = UserMessage.text(for: error)
            }
            // The answer can beat the `projects.order` event: on success wait for the mirror (`onChange` clears it).
            // Only this request's own value: a newer choice made meanwhile stays pending.
            if pendingGrouping == grouping, failed || store.projectGrouping == grouping { pendingGrouping = nil }
        }
    }

    /// The header above the first project of a run in one parent folder: a button that collapses or expands the group.
    private func groupHeader(_ folder: String, parentPath: String, isCollapsed: Bool) -> some View {
        Button {
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
                scene.state.setGroup(parentPath, collapsed: !isCollapsed)
            }
        } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                Text(folder)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isCollapsed ? "collapsed" : "expanded")
        .accessibilityIdentifier("group-header-\(parentPath)")
    }

    /// The project header: the project's home (selectable, tagged with its session id) when it has one, else a plain
    /// header. One view chain either way, so its identity (popover, animations) survives a home appearing. The tag must be
    /// a plain `SessionID` (`headerTag`): the List ignores an `Optional<SessionID>` tag, so the home would never select.
    private func headerRow(_ section: SidebarModel.ProjectSection) -> some View {
        header(section)
            .listRowInsets(Self.headerInsets)
            .background(NativeSelectionSuppressor().accessibilityHidden(true))
            .listRowBackground(SidebarSelectionBackground(selected: section.home.map { scene.selectedSessionID == $0.id } ?? false))
            .tag(section.headerTag)
            .selectionDisabled(section.home == nil)
    }

    /// Full (the home has been used) or minimal (tile and name) by the home's `isAlive`; it sets
    /// `project-header-<name>` and `new-session-<name>` itself.
    private func header(_ section: SidebarModel.ProjectSection) -> some View {
        SidebarProjectHeader(
            section: section, store: host.store, slots: host.slots, icons: host.projectIcons, selected: section.home.map { scene.selectedSessionID == $0.id } ?? false,
            onNewSession: { scene.newSessionProject = section.id },
            respond: { respond(to: $0, store: host.store) },
            showsPopover: tintBinding(section.id),
            menu: { headerMenu(section) },
            popover: { headerPopover(section) }
        )
    }

    @ViewBuilder
    private func headerMenu(_ section: SidebarModel.ProjectSection) -> some View {
        let store = host.store
        let project = store.projects.first { $0.id == section.id }
        if let home = section.home, let session = store.session(home.id) {
            Button("Open Home") { openHome(of: section) }
                .accessibilityIdentifier("project-home-\(section.name)")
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
                        scene.errorMessage = UserMessage.text(for: error)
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
                        scene.errorMessage = UserMessage.text(for: error)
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
                Button("Archive…", role: .destructive) { scene.confirmingArchive = session }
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
                    scene.errorMessage = UserMessage.text(for: error)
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
