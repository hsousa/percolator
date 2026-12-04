import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The selected session (#435): its daemon layout without tab strips. Compact width shows one tab; regular width shows
/// main's tab beside one secondary column (side or bottom). No captions (#1262): every pane scrolls under the glass nav
/// bar, whose title menu (`TabsMenu`) names the pane shown, lists every open tab by area and changes the layout only
/// through the daemon (`WorkspaceActions`). Rules: PercolatorUI `WorkspacePresentation`.
/// Showing the session clears its unread mark while the app is in front (`SessionsListRules.marksSeen`).
/// Kept across sessions (ADR 0016, #796): its view state is the shown session's `WorkspaceViewState` in the scene's
/// `SceneViewMemory`, never `@State`, so the agent surface below stays when another session is shown.
struct SessionWorkspace: View {
    let session: Session
    let host: HostConnection
    /// The host's registries; nil for a moment after the host is added or its store replaced (`HostScopes`).
    let scope: HostScope?
    /// The window's composer drafts (the shell's).
    let drafts: ComposerDrafts
    let testAttachFile: URL?
    @Binding var scene: ClientSceneState
    let memory: SceneViewMemory
    /// Preview tabs' language and Wrap Lines (#1172), app-wide.
    let textOptions: PreviewTextOptions

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    /// This session's dots (#67), last secondary region, New Tab sheet and alerts.
    private var state: WorkspaceViewState { memory.workspace(for: session.id) }

    private var isCompact: Bool { sizeClass != .regular }

    private var presentation: WorkspacePresentation { presentation(of: session) }

    /// `session` as this workspace presents it (the shown one, or the one a reveal names: `followReveals`).
    private func presentation(of session: Session) -> WorkspacePresentation {
        let state = memory.workspace(for: session.id)
        return WorkspacePresentation(
            session: session, selection: scene.selections[session.id.description] ?? SurfaceSelection(),
            focus: scene.focus(in: session), lastSecondary: state.lastSecondary, unseen: state.unseen, isCompact: isCompact
        )
    }

    private var actions: WorkspaceActions {
        let state = Bindable(state)
        return WorkspaceActions(
            store: host.store, session: session, isCompact: isCompact, scene: $scene, lastSecondary: state.lastSecondary,
            errorMessage: state.errorMessage
        )
    }

    private var projectName: String? { host.store.projects.first { $0.id == session.projectID }?.name }

    var body: some View {
        let presentation = presentation
        let state = state
        content(presentation)
            // A marker behind the content, never a container around it: SwiftUI merges a container with the one the
            // shown surface makes, and one of the two ids (`agent-surface`) is lost.
            // One point at the top leading corner: an element as large as the detail answered accessibility hit tests
            // over the transcript once it ran under the bar (#1262), above the rows' own elements.
            .background(alignment: .topLeading) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(session.name)
                    .accessibilityIdentifier("session.detail")
            }
            // The title menu draws the title; this one names the screen (accessibility, the system's back menu).
            .navigationTitle(session.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(presentation) }
            .sheet(isPresented: Bindable(state).showsNewTab) {
                NewTabSheet(layout: presentation.layout, actions: actions)
            }
            .onChange(of: presentation.prunedUnseen) { _, pruned in if pruned != state.unseen { state.unseen = pruned } }
            .task(id: SeenKey(id: session.id, unread: session.unread, active: scenePhase == .active)) {
                guard SessionsListRules.marksSeen(session, isActive: scenePhase == .active) else { return }
                _ = try? await host.store.markSeen(session.id)
            }
            // One subscription per store, never per session (the stream replays nothing: a resubscribe on each switch
            // could miss a reveal); each reveal is matched against the session shown when it arrives.
            .task(id: ObjectIdentifier(host.store)) { await followReveals() }
            .alert("Couldn’t change the tabs", isPresented: Binding(
                get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(state.errorMessage ?? "")
            }
            .alert(
                state.confirmingClose?.title ?? "", isPresented: Binding(
                    get: { state.confirmingClose != nil }, set: { if !$0 { state.confirmingClose = nil } }
                ), presenting: state.confirmingClose
            ) { confirmation in
                Button(confirmation.confirmLabel, role: .destructive) {
                    Task { await actions.close(confirmation.surface) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message)
            }
    }

    @ViewBuilder private func content(_ presentation: WorkspacePresentation) -> some View {
        if presentation.isEmpty {
            NoTabsView { [state] in state.showsNewTab = true }
        } else if isCompact {
            surface(presentation.compactShown)
        } else {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    column(presentation.mainShown)
                    if presentation.secondaryRegion != nil {
                        Divider()
                        column(presentation.secondaryShown)
                            .frame(width: proxy.size.width * presentation.layout.sideFraction.clamped(to: 0.3 ... 0.5))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("workspace.secondary")
                            .transition(.move(edge: .trailing))
                    }
                }
            }
        }
    }

    /// A pane without a caption (#1262): it meets the nav bar, so its scroll view runs under the glass.
    private func column(_ surface: Surface?) -> some View {
        self.surface(surface).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The agent (#982), simulator (#294), browser (#444), Tasks (#926), preview (#1173) and diff (#441) surfaces; every
    /// other surface is a placeholder until its iOS twin lands (#437-#443).
    @ViewBuilder private func surface(_ surface: Surface?) -> some View {
        if case .diff? = surface {
            if let scope, scope.store === host.store {
                DiffTab(
                    session: session, scope: scope, state: state, isCompact: isCompact,
                    openFile: { [actions] path in Task { await actions.openPreview(path: path) } }
                )
                // Another session's (or scope's) diff is a new view: its own leases.
                .id(DiffTabKey(scope: ObjectIdentifier(scope), session: session.id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .preview(let id)? = surface {
            if let scope, scope.store === host.store {
                PreviewTab(
                    tabID: id, session: session, scope: scope, memory: memory, textOptions: textOptions,
                    // The rendered Markdown's file links (#479).
                    openPreview: { [actions] path in Task { await actions.openPreview(path: path) } },
                    onFocus: { [session] in
                        if scene.focus(in: session) != .preview(id) { scene.setFocus(.preview(id), in: session) }
                    }
                )
                .id(PreviewTabKey(scope: ObjectIdentifier(scope), tab: id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .tasks(let id)? = surface {
            if let scope, scope.store === host.store {
                TasksTab(agentID: id, scope: scope, model: memory.tasks(for: id))
                    .id(TasksTabKey(scope: ObjectIdentifier(scope), agent: id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .simulator(let id)? = surface {
            if let scope, scope.store === host.store {
                SimulatorTab(tabID: id, session: session, scope: scope, drafts: drafts, scene: $scene,
                             revealAgent: { agent in await actions.show(.agent(agent)) })
                    .id(SimulatorTabKey(scope: ObjectIdentifier(scope), tab: id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .browser(let id)? = surface {
            if let scope, scope.store === host.store {
                BrowserTab(tabID: id, session: session, scope: scope, close: { await actions.close(.browser(id)) })
                    .id(BrowserTabKey(scope: ObjectIdentifier(scope), tab: id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .agent(let id)? = surface {
            if let scope, scope.store === host.store {
                // No `.id`: one tab for every agent shown here (ADR 0016).
                AgentTab(
                    agentID: id, session: session, scope: scope, hostName: host.name,
                    hasSurfaceFocus: presentation.holdsSurfaceFocus(.agent(id)), drafts: drafts,
                    testAttachFile: testAttachFile, scene: $scene, state: memory.surfaces.state(for: id),
                    // The composer's tasks chip and the transcript's task links (#926).
                    openTasks: { [actions, memory] key in
                        Task { await actions.openTasks(agent: id, selecting: key, model: memory.tasks(for: id)) }
                    },
                    // The transcript's file links and the viewer's Open in Tab (#479).
                    openPreview: { [actions] path in Task { await actions.openPreview(path: path) } }
                )
                // A replaced store is a new scope: its registries and sessions are new, so is the surface.
                .id(ObjectIdentifier(scope))
                .modifier(TranscriptBarMinimizing())
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let surface {
            SurfacePlaceholderView(placeholder: SurfacePlaceholder(surface: surface, session: session, hostName: host.name))
        } else {
            Color.clear
        }
    }

    @ToolbarContentBuilder private func toolbar(_ presentation: WorkspacePresentation) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            TabsMenu(
                presentation: presentation,
                subtitle: WorkspacePresentation.subtitle(
                    session: session.name, project: projectName, host: host.name, isCompact: isCompact),
                actions: actions, newTab: { [state] in state.showsNewTab = true }, confirmClose: confirmClose
            )
        }
        if !isCompact, presentation.canToggleSecondary {
            ToolbarItem(placement: .topBarTrailing) {
                let shown = presentation.secondaryRegion != nil
                Button(shown ? "Hide Side Column" : "Show Side Column", systemImage: "sidebar.trailing") {
                    Task { await actions.toggleSecondary(show: !shown) }
                }
                .accessibilityIdentifier("workspace.secondary.toggle")
            }
        }
    }

    /// Asks first where the shared rule says so (an agent tab); closes at once otherwise.
    private func confirmClose(_ surface: Surface) {
        if let confirmation = TabCloseConfirmation(closing: surface, in: session) {
            state.confirmingClose = confirmation
        } else {
            Task { await actions.close(surface) }
        }
    }

    /// `layout.revealed` (#67): selects the tab in its region (`ClientSceneState.reveal`); regular width shows it (its
    /// column switches to that region), compact keeps what it shows and dots the tab. A range goes to the tab's editor.
    private func followReveals() async {
        for await reveal in host.store.layoutReveals() {
            // The session shown now: the workspace is kept across sessions (#796), its task outlives the one it began on.
            guard let current = host.store.session(reveal.sessionID), current.id == scene.selectedSession else { continue }
            let before = presentation(of: current)
            // Compact shows main's selection when nothing has focus: pin what is shown, so the reveal never switches it.
            if before.isCompact, scene.focus(in: current) == nil, let shown = before.compactShown {
                scene.setFocus(shown, in: current)
            }
            guard scene.reveal(reveal, on: host.ref, session: current) else { continue }
            // A range (#1174, #1227): the preview tab's editor selects it, now or once it is up.
            memory.revealSelection(of: reveal, in: current)
            if !isCompact, let region = current.effectiveLayout.region(of: reveal.surface), region != .main {
                memory.workspace(for: current.id).lastSecondary = region
            }
            let state = memory.workspace(for: current.id)
            state.unseen = before.isCompact ? before.unseen(afterRevealing: reveal.surface, current: state.unseen) : state.unseen
        }
    }

    /// A simulator tab's identity: another tab, or a replaced store (new registries), is a new view and controller.
    private struct SimulatorTabKey: Hashable {
        let scope: ObjectIdentifier
        let tab: SimulatorTabID
    }

    private struct DiffTabKey: Hashable {
        let scope: ObjectIdentifier
        let session: SessionID
    }

    private struct PreviewTabKey: Hashable {
        let scope: ObjectIdentifier
        let tab: PreviewTabID
    }

    private struct BrowserTabKey: Hashable {
        let scope: ObjectIdentifier
        let tab: BrowserTabID
    }

    /// Another agent's (or scope's) Tasks tab is a new view: its own lease.
    private struct TasksTabKey: Hashable {
        let scope: ObjectIdentifier
        let agent: AgentID
    }

    private struct SeenKey: Equatable {
        let id: SessionID
        let unread: Bool
        let active: Bool
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

/// On an iPhone (the Duo's unfolded screen above all) the nav bar minimizes while the person scrolls up through the
/// transcript and comes back on a scroll down or a tap (#1262). The safe area stays put as it does: the transcript already
/// runs under the bar, and a viewport that resized with the bar would re-pin under the finger (#1106).
private struct TranscriptBarMinimizing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27, *), UIDevice.current.userInterfaceIdiom == .phone {
            content
                .toolbarMinimizationBehavior(.onScrollUp, for: .navigationBar)
                .toolbarMinimizationSafeAreaAdjustment(.disabled, for: .navigationBar)
        } else {
            content
        }
    }
}

/// A tab without an iOS surface yet: its symbol, title and where to use it. Never a blank view.
struct SurfacePlaceholderView: View {
    let placeholder: SurfacePlaceholder

    var body: some View {
        ContentUnavailableView {
            Label(placeholder.title, systemImage: placeholder.symbol)
        } description: {
            Text(placeholder.message)
        }
        .emptyStateFill()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workspace.placeholder")
    }
}

/// Safety net: a session whose layout lost every tab (the core agent's can't be closed).
private struct NoTabsView: View {
    let newTab: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No tabs open", systemImage: "rectangle.stack")
        } description: {
            Text("Every tab of this session was closed.")
        } actions: {
            Button("New Tab…", systemImage: "plus", action: newTab)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("workspace.empty.newTab")
        }
        .emptyStateFill()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.empty")
    }
}
