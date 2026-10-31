import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UniformTypeIdentifiers

/// A row in its own view: its account badge reads the session, so only this row follows that session's changes and
/// the list (built from `sidebarSessions`) isn't re-run by them.
private struct SidebarSessionRow: View {
    let row: SidebarModel.Row
    let store: DaemonStore

    var body: some View {
        SessionRow(
            name: row.name, kind: row.kind, badge: row.badge,
            sharedWorkspace: row.sharedWorkspace, isArchived: row.isArchived,
            account: accountBadge(for: store.session(row.id)), runningTasks: row.runningTasks
        )
    }

    private func accountBadge(for session: Session?) -> SessionRow.AccountBadge? {
        guard let session else { return nil }
        let projectDefault = store.projects.first { $0.id == session.projectID }?.defaultAccountID
        guard AccountDisplay.showsBadge(for: session.accountID, projectDefault: projectDefault, globalDefault: store.defaultAccountID, in: store.accounts)
        else { return nil }
        return SessionRow.AccountBadge(
            label: AccountDisplay.label(for: session.accountID, in: store.accounts),
            needsAttention: AccountDisplay.status(for: session.accountID, in: store.accounts) != .ok
        )
    }
}

/// What animates the project list: the order of the projects and whether they are grouped.
private struct GroupingAnimationKey: Equatable {
    let ids: [ProjectID]
    let grouped: Bool
    let collapsed: Set<String>
}

struct SidebarView: View {
    private struct PendingArchive {
        let session: Session
        let removeWorktree: Bool
    }

    @Bindable var scene: SceneModel
    let host: HostScope
    @State private var showsFolderPicker = false
    @State private var confirmingArchive: Session?
    @State private var renaming: Session?
    @State private var dirtyArchive: PendingArchive?
    /// The grouping just chosen and not yet confirmed by the daemon's `projects.order` event, so the toggle shows the
    /// choice at once instead of snapping back until the event arrives.
    @State private var pendingGrouping: ProjectGrouping?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { HostButton(scene: scene) }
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
            filter: scene.state.sidebarFilter, showArchived: scene.state.showArchived,
            groupByParent: store.projectGrouping.groupByParent, collapsedGroups: scene.state.collapsedParentPaths
        )
        return List(selection: $scene.selectedSessionID) {
            // A collapsed group lists only its header; the sections of its other projects have nothing to show.
            ForEach(model.sections.filter { !$0.isCollapsed || $0.groupHeader != nil }) { section in
                Section {
                    if let folder = section.groupHeader, let parentPath = section.groupParentPath {
                        groupHeader(folder, parentPath: parentPath, isCollapsed: section.isCollapsed)
                            .selectionDisabled()
                            .transition(.opacity)
                    }
                    if !section.isCollapsed {
                        header(section)
                            .selectionDisabled()
                            .transition(.opacity)
                        ForEach(section.rows) { row in
                            SidebarSessionRow(row: row, store: store)
                                .accessibilityIdentifier("session-row-\(row.name)")
                                .tag(row.id)
                                .contextMenu { rowMenu(row, store: store) }
                                .transition(.opacity)
                        }
                        if showsArchiveToggle(section) {
                            archiveToggle(section)
                                .selectionDisabled()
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
        .toolbar {
            ToolbarItem { groupToggle(store: store) }
            ToolbarItem {
                Button("Add Project", systemImage: "folder.badge.plus") { showsFolderPicker = true }
                    .help("Add a project folder")
                    .accessibilityIdentifier("add-project")
            }
        }
        .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
            addProject(result)
        }
        .sheet(item: newSessionProjectBinding(in: store)) { project in
            NewSessionSheet(
                project: project, host: host, accounts: store.accounts, globalDefault: store.defaultAccountID
            ) { created, prompt in
                scene.didCreate(created, prompt: prompt)
            }
        }
        .sheet(item: $renaming) { session in
            RenameSessionSheet(session: session, host: host)
        }
        .confirmationDialog("Archive this session?", item: $confirmingArchive) { session in
            Button("Archive") { archive(session, removeWorktree: false, force: false) }
            if ownsWorktree(session) {
                Button("Archive and Remove Worktree", role: .destructive) {
                    archive(session, removeWorktree: true, force: false)
                }
            }
        } message: { session in
            Text("\(session.name) stops its agent and terminals.")
        }
        .alert("The worktree has uncommitted changes", item: $dirtyArchive) { pending in
            Button("Archive Anyway", role: .destructive) {
                archive(pending.session, removeWorktree: pending.removeWorktree, force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("Archiving \(pending.session.name) would discard them.")
        }
        .reportsPresentation("sidebar-folder-picker", isPresented: showsFolderPicker)
        .reportsPresentation("sidebar-archive", isPresented: confirmingArchive != nil)
        .reportsPresentation("sidebar-dirty-archive", isPresented: dirtyArchive != nil)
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

    private func color(of project: Project?) -> Color { ProjectTint.color(hex: project?.tint) }

    private func header(_ section: SidebarModel.ProjectSection) -> some View {
        let store = host.store
        let project = store.projects.first { $0.id == section.id }
        return HStack(spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                Circle().fill(color(of: project)).frame(width: 8, height: 8)
                Text(section.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("project-header-\(section.name)")
            .accessibilityValue(project?.tint ?? "default")
            Spacer()
            Button("New Session", systemImage: "plus") { scene.newSessionProject = section.id }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("New session in \(section.name)")
                .accessibilityIdentifier("new-session-\(section.name)")
        }
        .contextMenu {
            Button("Tint…") { scene.tintProject = section.id }
            if showsArchiveToggle(section) {
                Button(archiveToggleTitle(section)) { toggleArchived(section.id) }
            }
            if let project, AccountPickerModel.offersChoice(
                accounts: store.accounts, projectDefault: project.defaultAccountID, globalDefault: store.defaultAccountID) {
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
        }
        .popover(isPresented: tintBinding(section.id)) {
            if let project { TintPopover(project: project, scene: scene, host: host) }
        }
    }

    private func showsArchiveToggle(_ section: SidebarModel.ProjectSection) -> Bool {
        section.archivedCount > 0 || scene.state.showArchived.contains(section.id)
    }

    private func archiveToggleTitle(_ section: SidebarModel.ProjectSection) -> String {
        scene.state.showArchived.contains(section.id) ? "Hide Archived" : "Show \(section.archivedCount) Archived"
    }

    /// The section's last row: shows or hides the project's archived sessions.
    private func archiveToggle(_ section: SidebarModel.ProjectSection) -> some View {
        Button(archiveToggleTitle(section)) { toggleArchived(section.id) }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("show-archived-\(section.name)")
    }

    /// The account new sessions in the project start with: nil inherits the global default, `default` is an explicit
    /// Default. The selection is the raw value (no tag normalization), so the two stay distinct.
    private func defaultAccountPicker(_ project: Project, store: DaemonStore) -> some View {
        let selection = Binding<AccountID?>(
            get: { project.defaultAccountID },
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
            let entries = AccountPickerModel.projectEntries(
                accounts: store.accounts, selection: project.defaultAccountID, global: store.defaultAccountID)
            ForEach(entries) { entry in
                AccountPickerEntryRow(entry: entry, showsSubtitle: false).tag(entry.accountID)
            }
        }
        .accessibilityIdentifier("project-default-account")
    }

    /// The session's account, shown only when it isn't the project's default (or needs attention).
    @ViewBuilder
    private func rowMenu(_ row: SidebarModel.Row, store: DaemonStore) -> some View {
        if let session = store.session(row.id), !row.isArchived {
            Button("Rename…") { renaming = session }
                .disabled(!RenameSessionModel.canRename(session))
                .accessibilityIdentifier("session-menu-rename")
            Button("New Session…") { scene.newSessionProject = session.projectID }
            if let agent = session.agents.first {
                Button("Open Agent in Terminal") {
                    let actions = WorkspaceActions(store: store, scene: scene)
                    Task { await actions.openAgentInTerminal(agent.id, in: session) }
                }
                .disabled(!session.canOpenAgentInTerminal)
            }
            if case let .worktree(path, _, _, _) = session.workspace {
                Button("Reveal Worktree in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            if !store.accounts.isEmpty || session.accountID != nil {
                SessionAccountMenu(session: session, scene: scene, host: host)
            }
            Divider()
            Button("Archive…", role: .destructive) { confirmingArchive = session }
        }
    }

    // MARK: Actions

    /// Shows or hides the project's archived sessions; hiding drops an archived selection (and its tab state).
    private func toggleArchived(_ id: ProjectID) {
        if scene.state.showArchived.contains(id) {
            scene.state.showArchived.remove(id)
            scene.reconcile(with: host.store.sessions)
        } else {
            scene.state.showArchived.insert(id)
        }
    }

    private func tintBinding(_ id: ProjectID) -> Binding<Bool> {
        Binding(get: { scene.tintProject == id }, set: { if !$0 { scene.tintProject = nil } })
    }

    private func newSessionProjectBinding(in store: DaemonStore) -> Binding<Project?> {
        Binding(
            get: { project(scene.newSessionProject, in: store) },
            set: { scene.newSessionProject = $0?.id }
        )
    }

    private func project(_ id: ProjectID?, in store: DaemonStore) -> Project? {
        id.flatMap { id in store.projects.first { $0.id == id } }
    }

    private func ownsWorktree(_ session: Session) -> Bool {
        if case .worktree(_, _, _, true) = session.workspace { true } else { false }
    }

    private func addProject(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            Task {
                do {
                    try await host.store.addProject(path: url.path)
                } catch {
                    scene.errorMessage = UserMessage.text(for: error)
                }
            }
        case .failure(let error):
            scene.errorMessage = error.localizedDescription
        }
    }

    private func archive(_ session: Session, removeWorktree: Bool, force: Bool) {
        Task {
            do {
                try await host.store.archiveSession(session.id, removeWorktree: removeWorktree, force: force)
                scene.didArchive(session.id, agents: session.agents.map(\.id))
            } catch let error as ProtocolError where error.code == .workspaceDirty {
                dirtyArchive = PendingArchive(session: session, removeWorktree: removeWorktree)
            } catch {
                scene.errorMessage = UserMessage.text(for: error)
            }
        }
    }
}
