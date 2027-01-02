import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project without a workspace (#892, ADR 0067: an older daemon, or one that couldn't be made): Overview or Settings,
/// chosen in the toolbar (per window, `projectPageTabs`). With one, both are tabs of `SessionWorkspaceView`.
struct ProjectPage: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let tab = Binding(
            get: { scene.projectPageTabs[project.id] ?? .overview },
            set: { scene.projectPageTabs[project.id] = $0 }
        )
        Group {
            switch tab.wrappedValue {
            case .overview: ProjectOverview(project: project, scene: scene, host: host)
            case .settings: ProjectSettingsForm(project: project, scene: scene, host: host)
            }
        }
        .id(project.id)
        // The window reads "<project> – Project", as a session's reads "<session> – <project · branch>".
        .navigationTitle(project.name)
        .navigationSubtitle(Text("Project"))
        .toolbar {
            ToolbarItem(placement: .principal) {
                // Segments expose no accessibility ids (macOS 27): UI tests pick them by title under `project-page-tabs`.
                Picker("Page", selection: tab) {
                    ForEach(ProjectPageTab.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("project-page-tabs")
            }
        }
    }
}

/// The Overview: header (tile, name, path · branch, Settings, New Session), counts and defaults, the workspace's closed
/// chats, then the archived history. Fed by the project and the store's sessions.
struct ProjectOverview: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let store = host.store
        let model = ProjectPageModel(
            project: project, sessions: store.sidebarSessions.filter { $0.status != .archived } + store.archivedSessions, accounts: store.accounts, globalDefaults: store.defaultAccountIDs,
            landingApprovals: store.landingApprovals, workspace: store.workspace(of: project.id), providerName: { ProviderDisplay.name(for: store.providerInfo(for: $0)) }
        )
        Form {
            if store.offersSetup(project) {
                Section {
                    ProjectSetupCard(projectName: project.name, setUp: { await actions.setUpProject(project.id) }, dismiss: { await actions.dismissProjectSetup(project.id) })
                }
            }
            if let notice = store.setupNotice(project) {
                Section {
                    ProjectSetupNoticeCard(
                        notice: notice, review: { await actions.setUpProject(project.id) },
                        dismiss: { await actions.dismissSetupChange(project.id, change: $0) })
                }
            }
            Section {
                header(model)
                LabeledContent("Live sessions") { value(model.liveSummary, id: "project-live") }
                if let worktrees = model.worktrees {
                    LabeledContent("Worktrees") { value(worktrees, id: "project-worktrees") }
                }
                LabeledContent("Defaults") { value(model.defaults, id: "project-defaults") }
            }
            MergeQueueOverview(project: project, scene: scene, host: host)
            if !model.closedChats.isEmpty {
                Section("Closed Chats") {
                    ForEach(model.closedChats) { closedChat($0) }
                }
            }
            ArchivedHistorySection(rows: model.history, scene: scene, host: host, idPrefix: "project", title: "Archived Sessions")
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: store.offersSetup(project))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: store.setupNotice(project))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-page")
    }

    private static let tileSize = SidebarMetrics.tile * 1.5

    private func header(_ model: ProjectPageModel) -> some View {
        let icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        let iconData: Data? = if case .image(let token) = icon { host.projectIcons.image(for: project.id, token: token) } else { nil }
        return HStack(spacing: Spacing.l) {
            // The sidebar's tile at 1.5x.
            ProjectTile(
                icon: icon, tint: ProjectTint.shown(project.settings),
                image: iconData.map { ProjectTileImage(project: project.id, data: $0) }
            )
            .environment(\.sidebarGeometry, .macTile(side: Self.tileSize))
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: model.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityIdentifier("project-page-title")
                    .id(model.title)
                Text(verbatim: model.location)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(model.location)
                    .accessibilityIdentifier("project-location")
                    .id(model.location)
            }
            Spacer()
            Button("Settings", systemImage: "gearshape") { actions.showProjectSettings(project.id) }
                .controlSize(.large)
                .accessibilityIdentifier("project-open-settings")
            Button("New Session", systemImage: "plus") { scene.requestNewSession(in: project.id) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("project-new-session")
        }
        .padding(.vertical, Spacing.s)
    }

    /// A chat closed in the workspace: Reopen brings its tab back with its conversation.
    private func closedChat(_ chat: ProjectPageModel.ClosedChat) -> some View {
        let provider = host.store.providerInfo(for: chat.provider)
        let name = chat.name ?? ProviderDisplay.name(for: provider)
        return LabeledContent {
            Button("Reopen") {
                guard let workspace = host.store.workspace(of: project.id) else { return }
                Task { await actions.openAgentTab(chat.id, in: workspace) }
            }
            .controlSize(.small)
            .help("Reopen \(name)")
            .accessibilityIdentifier("project-reopen-chat-\(chat.id.description)")
        } label: {
            Text(verbatim: name).lineLimit(1).truncationMode(.tail)
        }
    }

    private var actions: WorkspaceActions { WorkspaceActions(store: host.store, scene: scene) }

    /// Keyed by its text: a grouped Form's accessibility copy would otherwise keep the first value.
    private func value(_ text: String, id: String) -> some View {
        Text(verbatim: text).accessibilityIdentifier(id).id(text)
    }
}

/// The project's merge queue on its page (#1592), hidden until first used. A view of its own: a queue's change re-runs only it.
private struct MergeQueueOverview: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let store = host.store
        let queue = store.supportsMergeQueue ? store.mergeQueue(of: project.id) : nil
        if MergeQueueSectionModel.shows(queue), let model = MergeQueueSectionModel(queue: queue, sessionName: { store.session($0)?.name }) {
            if let pending = store.mergeConsent(in: project.id), !hasAgent(pending.request.sessionID) {
                // Nothing else can ask: the session that submitted has no agent whose transcript shows the card.
                Section {
                    MergeQueueConsentPanel(pending: pending, drafts: store.mergeConsentDrafts) { [weak store] in try await store?.answerMergeConsent($0, $1) }
                        .id(pending.id)
                }
            }
            MergeQueueSections(model: model, actions: actions(store))
        }
    }

    private func hasAgent(_ session: SessionID) -> Bool { host.store.session(session)?.agents.isEmpty == false }

    private func actions(_ store: DaemonStore) -> MergeQueueActions {
        let actions = WorkspaceActions(store: store, scene: scene)
        let id = project.id
        return MergeQueueActions(
            open: { scene.selectedSessionID = $0 },
            log: { scene.mergeQueueLog = $0 },
            remove: { actions.removeFromMergeQueue($0) },
            pause: { actions.mergeQueue { try await $0.pauseMergeQueue(id) } },
            resume: { actions.mergeQueue { try await $0.resumeMergeQueue(id) } },
            updateFolder: { force in await actions.mergeQueue { try await $0.updateProjectFolder(id, force: force) }.value }
        )
    }
}
