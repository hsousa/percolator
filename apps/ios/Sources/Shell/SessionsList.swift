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
    @Binding var scene: ClientSceneState
    let device: String

    @State private var query = ""
    /// A detach awaiting the person's answer (#704), from a child row's long-press menu.
    @State private var detaching: DetachConfirmation?
    @State private var errorText: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            collapsedGroups: searching ? [] : scene.collapsedGroupIDs, collapsedParents: searching ? [] : scene.collapsedParentIDs
        )
        let items = model.items(matching: query) { row in
            row.git?.branch ?? store.session(row.id).flatMap(SidebarRowInputs.fallbackBranch(of:))
        }
        // One card per group (its members together under its header) or per top-level project (#621).
        return List(selection: $scene.selection) {
            // Agents asking to start a child session (#699): the person answers here, oldest first (the Mac shows the card
            // in the asking session's surface; this app has none yet).
            if !store.pendingSpawnApprovals.isEmpty {
                Section {
                    ForEach(store.pendingSpawnApprovals) { request in
                        SpawnApprovalRow(request: request) { id, answer in try await store.answerSpawnApproval(id, answer) }
                            .id(request.id)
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
            ForEach(SidebarModel.cards(items)) { card in
                switch card {
                case .group(let group, let members):
                    Section {
                        ForEach(members) { section in
                            ProjectRows(
                                section: section, store: store, endsBeforeAnotherProject: section.id != members.last?.id,
                                actions: rowActions
                            )
                        }
                    } header: {
                        // Search ignores collapse: a toggle then would change nothing visible.
                        GroupHeaderButton(header: group) { toggle(group) }
                            .disabled(searching)
                    }
                case .project(let section):
                    Section {
                        ProjectRows(section: section, store: store, endsBeforeAnotherProject: false, actions: rowActions)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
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
            toggleChildren: { id, collapsed in
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setParent(id, collapsed: collapsed) }
            },
            requestDetach: { detaching = $0 },
            revokeBudget: { id in
                Task {
                    do { try await host.store.revokeSpawnBudget(sessionID: id) } catch { errorText = ErrorMessage.text(for: error) }
                }
            }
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

/// A group's header: a quiet small-caps label (#894), and while collapsed its project count and the waiting sessions
/// inside. Tap toggles.
private struct GroupHeaderButton: View {
    let header: SidebarModel.GroupHeader
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Spacing.s) {
                Text(header.name).lineLimit(1)
                    .textCase(nil)
                    .font(.footnote.weight(.semibold).smallCaps())
                if header.isCollapsed {
                    Text(verbatim: "· \(header.projectCount)").fontWeight(.regular)
                }
                Spacer(minLength: Spacing.s)
                if header.isCollapsed, header.attentionCount > 0 {
                    Text(verbatim: "\(header.attentionCount)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, Spacing.s)
                        .background(.statusWaiting, in: Capsule())
                }
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(header.isCollapsed ? -90 : 0))
                    .imageScale(.small)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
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

/// A project's header row and its session rows. `endsBeforeAnotherProject`: another project follows in the same card, so
/// the separator under its last row runs from the row's leading edge instead of the title (#621).
private struct ProjectRows: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let endsBeforeAnotherProject: Bool
    let actions: SessionRowActions

    var body: some View {
        // The header opens the project page (#892); the project's sessions follow it.
        let rows = section.visibleRows
        ProjectHeaderRow(section: section, store: store)
            .listRowInsets(ProjectTreeInsets.insets)
            .modifier(ProjectEndSeparator(active: endsBeforeAnotherProject && rows.isEmpty))
        ForEach(rows) { row in
            SessionRow(row: row, section: section, store: store, actions: actions).tag(SceneSelection.session(row.id))
                .listRowInsets(ProjectTreeInsets.insets)
                .modifier(ProjectEndSeparator(active: endsBeforeAnotherProject && row.id == rows.last?.id))
        }
    }
}

/// The tree's rows pad themselves vertically (`SidebarSessionRowView`, `SidebarProjectHeaderView`), so the trunk runs
/// unbroken from one List row to the next: no vertical row inset.
private enum ProjectTreeInsets {
    static let insets = EdgeInsets(top: 0, leading: Spacing.m, bottom: 0, trailing: Spacing.m)
}

/// The separator under a project's last row in a group's card starts at the row's leading edge, marking where the next
/// project begins; other separators start at the title.
private struct ProjectEndSeparator: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        // Only the active row gets the guide: an explicit one on any other row would override its title's implicit guide.
        if active {
            content.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        } else {
            content
        }
    }
}

/// A project's header row: selecting it shows the project page (#892).
private struct ProjectHeaderRow: View {
    let section: SidebarModel.ProjectSection
    let store: DaemonStore

    var body: some View {
        let project = store.projects.first { $0.id == section.id }
        SidebarProjectHeaderView(
            projectName: section.name, icon: ProjectIcon(resolved: project?.settings?.effectiveIcon),
            tint: ProjectTint.shown(project?.settings), showsTrunk: !section.rows.isEmpty, selected: false, hovering: false,
            onNewSession: nil
        )
        .tag(SceneSelection.project(section.id))
    }
}

/// What a session row's controls do (#704): the list owns the state they change.
private struct SessionRowActions {
    let toggleChildren: (SessionID, Bool) -> Void
    let requestDetach: (DetachConfirmation) -> Void
    let revokeBudget: (SessionID) -> Void
}

/// A session row: its own view so only it follows its session's account and provider. The long-press menu holds the
/// hierarchy's items (#704): a parent's Collapse/Expand Children and spawn budget, a child's Detach.
private struct SessionRow: View {
    let row: SidebarModel.Row
    let section: SidebarModel.ProjectSection
    let store: DaemonStore
    let actions: SessionRowActions

    var body: some View {
        let session = store.session(row.id)
        let leading = SidebarMetrics.headerHorizontalPadding
        SidebarSessionRowView(
            content: SidebarRowInputs.content(for: row, session: session, account: session.flatMap { rowAccount($0, store: store) }),
            providerBadge: rowProviderBadge(session, store: store),
            leadingInset: row.isNested
                ? SidebarMetrics.childTextInset(projectLeading: leading) : SidebarMetrics.sessionTextInset(projectLeading: leading),
            tree: SidebarTreePosition(
                projectLeading: leading, isLast: section.isLast(row), nesting: SidebarTreeNesting(row: row, in: section)
            ),
            rowID: "session-row-\(row.name)",
            toggleChildren: { actions.toggleChildren(row.id, !row.childrenCollapsed) }
        )
        .contextMenu {
            if row.children != nil {
                Button(row.childrenCollapsed ? "Expand Children" : "Collapse Children") {
                    actions.toggleChildren(row.id, !row.childrenCollapsed)
                }
            }
            if let budget = row.spawnBudget {
                Text(budget.menuLabel)
                Button("Revoke Spawn Budget") { actions.revokeBudget(row.id) }
            }
            if let parent = row.parentName {
                Button(DetachConfirmation.menuTitle(parent: parent)) {
                    let confirmation = DetachConfirmation.forMenu(row: row, in: section, layout: store.sidebar)
                        ?? DetachConfirmation(child: row.id, childName: row.name, parentName: parent)
                    actions.requestDetach(confirmation)
                }
                .accessibilityIdentifier("session-menu-detach")
            }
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
