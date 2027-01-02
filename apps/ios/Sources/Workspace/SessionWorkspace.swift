import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The selected session (#435), or the selected project's workspace (#1636): its daemon layout without tab bars. One pane, or a local split of any two tabs (#1263:
/// `SessionSplit` in `ClientSceneState`, the default at 900 pt and wider; never the daemon's collapse or fractions) with
/// a draggable divider. No captions (#1262): every pane scrolls under the glass nav bar, where each pane's title menu
/// (`TabsMenu`) names its tab, lists every open tab by area and changes the tab set only through the daemon
/// (`WorkspaceActions`). Rules: PercolatorUI `WorkspacePresentation`, `WorkspaceSplitGeometry`.
/// Showing an agent's tab clears that agent's unread mark while the app is in front (`SessionsListRules.agentsRead`).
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
    /// The window's width (the shell's) and the workspace's (written here): the split's rules read both.
    let width: SceneWidth
    /// The shown session's agents whose tabs are on screen (ADR 0056): what the scene reports as being looked at.
    let reportShown: @MainActor (ShownAgentTabs) -> Void
    /// The project's settings page, in the Settings sheet: Overview's gear, a Settings tab opened on the Mac.
    let openProjectSettings: @MainActor () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mergeQueueScene) private var mergeQueueScene

    /// This session's dots (#67), last secondary region, New Tab sheet and alerts.
    private var state: WorkspaceViewState { memory.workspace(for: session.id) }

    private var isCompact: Bool { sizeClass != .regular }

    /// `session` as this workspace presents it (the shown one, or the one a reveal names: `followReveals`) at `widths`.
    private func presentation(of session: Session, _ widths: WorkspaceWidth) -> WorkspacePresentation {
        let state = memory.workspace(for: session.id)
        return WorkspacePresentation(
            session: session, selection: scene.selections[session.id.description] ?? SurfaceSelection(),
            focus: scene.focus(in: session), lastSecondary: state.lastSecondary, unseen: state.unseen,
            split: scene.split(for: session.id), width: widths, providers: host.store.providers
        )
    }

    private func actions(_ widths: WorkspaceWidth) -> WorkspaceActions {
        let state = Bindable(state)
        return WorkspaceActions(
            store: host.store, session: session, width: widths, scene: $scene, lastSecondary: state.lastSecondary,
            errorMessage: state.errorMessage, confirmingClose: state.confirmingClose
        )
    }

    private var projectName: String? { host.store.projects.first { $0.id == session.projectID }?.name }

    var body: some View {
        // The workspace's own width decides whether two panes fit: read in the same pass that draws them.
        GeometryReader { proxy in
            let widths = WorkspaceWidth(window: width.window, workspace: proxy.size.width)
            workspace(presentation(of: session, widths), actions(widths))
                .background { BarRegionReader { [width] maxX in if width.barMaxX != maxX { width.barMaxX = maxX } } }
                .onChange(of: proxy.size.width, initial: true) { _, new in width.workspace = new }
        }
    }

    @ViewBuilder private func workspace(_ presentation: WorkspacePresentation, _ actions: WorkspaceActions) -> some View {
        let state = state
        content(presentation, actions)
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
            // The bar's centre (#1284): the one pane's title lines align leading once the system moved its menu off it.
            .background {
                Color.clear
                    .ignoresSafeArea()
                    .onGeometryChange(for: Double.self) { $0.frame(in: .global).midX } action: { state.detailMidX = $0 }
            }
            // The title menu draws the title; this one names the screen (accessibility, the system's back menu).
            .navigationTitle(session.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(presentation, actions) }
            .onChange(of: presentation.prunedUnseen) { _, pruned in if pruned != state.unseen { state.unseen = pruned } }
            // A full-screen tab closed (here or on another device): full screen ends with it (#1266).
            .onChange(of: presentation.fullScreenKept(state.fullScreen)) { _, kept in
                if kept != state.fullScreen { state.fullScreen = kept }
            }
            .task(id: SeenKey(id: session.id, agents: SessionsListRules.agentsRead(
                in: session, shown: presentation.shownAgents, isActive: scenePhase == .active))) {
                for agent in SessionsListRules.agentsRead(in: session, shown: presentation.shownAgents, isActive: scenePhase == .active) {
                    _ = try? await host.store.markSeen(session.id, agent: agent)
                }
            }
            .onChange(of: ShownAgentTabs(session: session.id, agents: presentation.shownAgents, panelTabs: presentation.shownPanelTabs), initial: true) { _, shown in
                reportShown(shown)
            }
            // One subscription per store, never per session (the stream replays nothing: a resubscribe on each switch
            // could miss a reveal); each reveal is matched against the session shown when it arrives.
            .task(id: ObjectIdentifier(host.store)) { await followReveals() }
            // A drag cut short by the split going (its `onEnded` never runs) leaves no live share behind.
            // ... and no right half's controls (their closures hold its surface's objects).
            .onChange(of: presentation.split == nil) { _, gone in
                if gone {
                    state.dragFraction = nil
                    // The next split measures its right pane anew (a rotation since would leave this one stale).
                    state.rightPaneMaxX = 0
                    state.clearPaneBars(.right)
                }
            }
            // A session left behind keeps no controls: shown again, its surfaces publish anew.
            .onChange(of: session.id) { old, _ in memory.workspace(for: old).clearPaneBars() }
            // Show and hide animate (#1263): the right half moves in from the trailing edge.
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: presentation.split.map { [$0.left, $0.right] })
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
                    Task { await actions.close(confirmation.surface, stoppingWork: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message)
            }
    }

    /// One pane, or the split: the left half keeps the one pane's place, so its surface stays when the split opens or
    /// closes; the right half moves in from the trailing edge.
    @ViewBuilder private func content(_ presentation: WorkspacePresentation, _ actions: WorkspaceActions) -> some View {
        if presentation.isEmpty {
            NoTabsView(kinds: presentation.newTabKinds, actions: actions)
        } else {
            GeometryReader { proxy in
                let total = proxy.size.width
                // A drag's live share only while a split shows (one cut short by the split going never narrows the pane).
                let fraction = presentation.split.map { state.dragFraction ?? $0.rightFraction }
                let right = fraction.map { WorkspaceSplitGeometry.rightWidth($0, width: total) }
                HStack(spacing: 0) {
                    pane(presentation.surface(in: nil), side: .left, presentation, actions)
                        .frame(width: right.map { max(0, total - $0 - 1) })
                        .frame(maxWidth: .infinity)
                        .onGeometryChange(for: Double.self) { $0.frame(in: .global).maxX } action: { state.dividerX = $0 }
                    if let split = presentation.split, let right, let fraction {
                        SplitDivider(width: total, fraction: fraction, state: state) { end in
                            switch end {
                            case .resize(let value): actions.setSplit(presentation.splitResized(value))
                            case .close(let kept): closeSplit(keeping: kept, presentation, actions)
                            }
                        } adjust: { value in
                            actions.setSplit(presentation.splitResized(value))
                        }
                        .zIndex(1)
                        pane(split.right, side: .right, presentation, actions)
                            .frame(width: right)
                            .onGeometryChange(for: Double.self) { $0.frame(in: .global).maxX } action: { state.rightPaneMaxX = $0 }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("workspace.split.right")
                            .transition(.move(edge: .trailing))
                    }
                }
            }
        }
    }

    /// A pane without a caption (#1262): it meets the nav bar, so its scroll view runs under the glass. Its surface's
    /// controls (#1264, `paneBar`) are kept for the bar with the surface that published them (`side` = .left for the
    /// one pane).
    private func pane(
        _ surface: Surface?, side: SplitSide, _ presentation: WorkspacePresentation, _ actions: WorkspaceActions
    ) -> some View {
        self.surface(surface, presentation, actions)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(PaneBarKey.self) { [state] bar in
                MainActor.assumeIsolated { state.setPaneBar(bar, for: side) }
            }
    }

    /// Show Alone or a fling: the split hides (marked closed) and the one pane shows the half kept.
    private func closeSplit(keeping pane: SplitSide, _ presentation: WorkspacePresentation, _ actions: WorkspaceActions) {
        actions.setSplit(presentation.splitClosed(), focus: presentation.split?[pane])
    }

    /// The agent (#982), simulator (#294), browser (#444), Tasks (#926), preview (#1173), diff (#441), terminal (#443)
    /// and panel (#1422) surfaces; every other surface is a placeholder until its iOS twin lands (#437-#442).
    @ViewBuilder private func surface(
        _ surface: Surface?, _ presentation: WorkspacePresentation, _ actions: WorkspaceActions
    ) -> some View {
        if surface == .overview, let project = host.store.project(session.projectID) {
            ProjectOverview(
                project: project, host: host, scene: $scene, mergeQueue: mergeQueueScene,
                reopen: { [actions] agent in await actions.openAgentTab(agent) },
                setup: ProjectSetupActions(
                    setUp: { [actions] in await actions.setUpProject() }, dismiss: { [actions] in await actions.dismissProjectSetup() },
                    dismissChange: { [actions] change in await actions.dismissSetupChange(change) }))
                .projectOverviewBar(of: project.id, openSettings: openProjectSettings)
                .id(project.id)
                .paneBarSurface(.overview)
        } else if case .settings? = surface {
            ProjectSettingsPointer(open: openProjectSettings)
        } else if case .diff? = surface {
            if let scope, scope.store === host.store {
                DiffTab(
                    session: session, scope: scope, state: state, isCompact: isCompact,
                    openFile: { [actions] path in Task { await actions.openPreview(path: path) } }
                )
                // Another session's (or scope's) diff is a new view: its own leases.
                .id(DiffTabKey(scope: ObjectIdentifier(scope), session: session.id))
                .paneBarSurface(.diff)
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
                .paneBarSurface(.preview(id))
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
                             fullScreen: fullScreen(.simulator(id)),
                             notes: memory.notes.model(for: PercolatorClient.SimulatorTabKey(session: session.id, tab: id), store: host.store),
                             lastViewed: memory.notes.lastViewedAgent(in: session, selection: scene.selection(in: session)),
                             showAgent: { agent in Task { await actions.openAgentTab(agent) } },
                             revealAgent: { agent in actions.show(.agent(agent)) })
                    .id(SimulatorTabKey(scope: ObjectIdentifier(scope), tab: id))
                    .paneBarSurface(.simulator(id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .terminal(let id)? = surface {
            if let scope, scope.store === host.store {
                TerminalTab(terminalID: id, session: session, scope: scope, scene: $scene,
                            restart: { [actions] terminal in await actions.restart(terminal) })
                    .id(TerminalTabKey(scope: ObjectIdentifier(scope), terminal: id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .browser(let id)? = surface {
            if let scope, scope.store === host.store {
                BrowserTab(tabID: id, session: session, scope: scope,
                           notes: memory.notes.model(for: PercolatorClient.BrowserTabKey(session: session.id, tab: id), store: host.store),
                           lastViewed: memory.notes.lastViewedAgent(in: session, selection: scene.selection(in: session)),
                           showAgent: { agent in Task { await actions.openAgentTab(agent) } },
                           fullScreen: fullScreen(.browser(id)),
                           close: { confirmClose(.browser(id), actions) })
                    .id(BrowserTabKey(scope: ObjectIdentifier(scope), tab: id))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if case .panel(let id)? = surface {
            if let scope, scope.store === host.store {
                PanelTab(tabID: id, session: session, scope: scope, close: { await actions.close(.panel(id)) })
                    // The width at the answer: the panel keeps these actions while it is on screen.
                    .transformEnvironment(\.panelHostActions) { [width] host in
                        host?.showOpened = { tab in Task { await self.actions(width.value).showOpened(tab) } }
                    }
                    .id(PanelTabViewKey(scope: ObjectIdentifier(scope), tab: id))
                    .paneBarSurface(.panel(id))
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

    /// The one pane's title menu centred, its controls (#1264) trailing; a split's two titles, each leading in its half
    /// (the right one at the divider), each half's controls trailing in it. ◫ toggles the session's last split wherever
    /// one fits (#1284: the only way into a split): `topBarTrailing` for the one pane, the right half's last control in
    /// a split.
    @ToolbarContentBuilder private func toolbar(
        _ presentation: WorkspacePresentation, _ actions: WorkspaceActions
    ) -> some ToolbarContent {
        let sessionLine = WorkspacePresentation.subtitle(
            of: session, project: projectName, host: host.name, isCompact: isCompact)
        // Each pane's second line: its tab's own (a page's host, a simulator's device), else the session line (#1262).
        let leftBar = state.paneBar(for: .left, showing: presentation.surface(in: nil))
        let rightBar = state.paneBar(for: .right, showing: presentation.split?.right)
        ToolbarItem(placement: .principal) {
            if presentation.split != nil {
                SplitTitleBar(state: state, rightEnd: WorkspaceSplitGeometry.rightHalfEnd(
                    paneMaxX: state.rightPaneMaxX, barMaxX: width.barMaxX)) {
                    tabsMenu(presentation, actions, pane: .left, subtitle: presentation.subtitle(
                        for: .left, published: leftBar?.subtitle, sessionLine: sessionLine))
                } leftControls: {
                    leftBar?.view
                } right: {
                    tabsMenu(presentation, actions, pane: .right, subtitle: presentation.subtitle(
                        for: .right, published: rightBar?.subtitle, sessionLine: sessionLine))
                } rightControls: {
                    rightBar?.view
                } toggle: {
                    // ◫ ends the right half (#1284): a bar button item reports no geometry, so the half ends at its
                    // pane's edge instead, with ◫ inside it.
                    Button { actions.setSplit(presentation.splitToggled()) } label: {
                        PaneBarIcon(systemImage: "rectangle.split.2x1")
                    }
                    .buttonStyle(.plain)
                    .glassEffect(in: .capsule)
                    .help("Hide Split")
                    .accessibilityLabel("Hide Split")
                    .accessibilityIdentifier("workspace.split.toggle")
                }
            } else {
                tabsMenu(presentation, actions, pane: nil, subtitle: presentation.subtitle(
                    for: nil, published: leftBar?.subtitle, sessionLine: sessionLine))
            }
        }
        if presentation.split == nil, let controls = leftBar {
            // Its own glass groups (`PaneBarGroup`), as in a split's half: the system's shared capsule would wrap them.
            ToolbarItem(placement: .topBarTrailing) { controls.view }
                .sharedBackgroundVisibility(.hidden)
        }
        if presentation.showsSplitToggle, presentation.split == nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Show Split", systemImage: "rectangle.split.2x1") { actions.setSplit(presentation.splitToggled()) }
                    .accessibilityIdentifier("workspace.split.toggle")
            }
        }
    }

    private func tabsMenu(
        _ presentation: WorkspacePresentation, _ actions: WorkspaceActions, pane: SplitSide?, subtitle: String?
    ) -> TabsMenu {
        TabsMenu(
            presentation: presentation, pane: pane, subtitle: subtitle, actions: actions,
            confirmClose: { confirmClose($0, actions) },
            closeSplit: { closeSplit(keeping: $0, presentation, actions) },
            enterFullScreen: { [state] surface in state.fullScreen = surface },
            barMidX: pane == nil ? state.detailMidX : nil,
            isLoading: { [scope, id = session.id] surface in
                guard case .panel(let tab) = surface else { return false }
                return scope?.panelLoading[PanelTabKey(session: id, tab: tab)] ?? false
            }
        )
    }

    /// `surface` shown full screen (#1266): the tab's own cover, presented while the workspace's state names it.
    private func fullScreen(_ surface: Surface) -> Binding<Bool> {
        let state = state
        return Binding(get: { state.fullScreen == surface }, set: { shown in
            if shown { state.fullScreen = surface } else if state.fullScreen == surface { state.fullScreen = nil }
        })
    }

    /// Asks first where the shared rule says so (a working agent); closes at once otherwise.
    private func confirmClose(_ surface: Surface, _ actions: WorkspaceActions) {
        if let confirmation = TabCloseConfirmation(closing: surface, in: session) {
            state.confirmingClose = confirmation
        } else {
            Task { await actions.close(surface) }
        }
    }

    /// `layout.revealed` (#67): selects the tab in its region (`ClientSceneState.reveal`). At 900 pt and wider it splits
    /// beside the agent unless the person closed the split here (`splitAfterRevealing`); otherwise the pane keeps what it
    /// shows and the tab gets its dot. A range goes to the tab's editor.
    private func followReveals() async {
        for await reveal in host.store.layoutReveals() {
            // The session shown now: the workspace is kept across sessions (#796), its task outlives the one it began on.
            guard let current = host.store.session(reveal.sessionID), scene.shows(current) else { continue }
            let before = presentation(of: current, width.value)
            // The one pane shows main's selection when nothing has focus: pin what is shown, so the reveal never switches it.
            if before.split == nil, scene.focus(in: current) == nil, let shown = before.single {
                scene.setFocus(shown, in: current)
            }
            guard scene.reveal(reveal, on: host.ref, session: current) else { continue }
            // A range (#1174, #1227): the preview tab's editor selects it, now or once it is up.
            memory.revealSelection(of: reveal, in: current)
            let state = memory.workspace(for: current.id)
            if let region = current.effectiveLayout.region(of: reveal.surface), region != .main { state.lastSecondary = region }
            if let split = before.splitAfterRevealing(reveal.surface) {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { scene.setSplit(split, for: current.id) }
            } else {
                state.unseen = before.unseen(afterRevealing: reveal.surface, current: state.unseen)
            }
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

    private struct TerminalTabKey: Hashable {
        let scope: ObjectIdentifier
        let terminal: TerminalID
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

    private struct PanelTabViewKey: Hashable {
        let scope: ObjectIdentifier
        let tab: PanelTabID
    }

    private struct SeenKey: Equatable {
        let id: SessionID
        let agents: [AgentID]
    }
}

/// The agents' and panel tabs one session shows on this scene.
struct ShownAgentTabs: Equatable {
    let session: SessionID
    let agents: Set<AgentID>
    let panelTabs: Set<PanelTabID>
}

/// The split's divider (#1263): a 1 pt line through the bar, in a 44 pt hit area. A drag resizes live (memory) and stores
/// the share on release; near half it snaps there (animated, with a haptic on the way in, as the Mac's); a release past
/// a pane's minimum closes the split keeping the other pane. VoiceOver adjusts it in steps. Rules: PercolatorUI
/// `WorkspaceSplitGeometry`.
private struct SplitDivider: View {
    let width: Double
    let fraction: Double
    let state: WorkspaceViewState
    let end: (WorkspaceSplitGeometry.DragEnd) -> Void
    let adjust: (Double) -> Void
    /// The share when the drag began (the live one moves under it).
    @State private var start: Double?
    /// Times a drag landed on the snap point: the haptic's trigger (never a stored share changing).
    @State private var snaps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(edges: .vertical)
            .overlay {
                Color.clear
                    .frame(width: WorkspaceSplitGeometry.dividerHitWidth)
                    .contentShape(Rectangle())
                    .gesture(drag)
                    .ignoresSafeArea(edges: .bottom)
            }
            .accessibilityElement()
            .accessibilityLabel("Split Divider")
            .accessibilityValue("\(WorkspaceSplitGeometry.percent(fraction, width: width))%")
            .accessibilityHint("Adjusts the right pane’s width.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(WorkspaceSplitGeometry.adjusted(fraction, increment: true, width: width))
                case .decrement: adjust(WorkspaceSplitGeometry.adjusted(fraction, increment: false, width: width))
                @unknown default: break
                }
            }
            .accessibilityIdentifier("workspace.split.divider")
            .sensoryFeedback(.impact(weight: .medium), trigger: snaps)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                let from = start ?? fraction
                if start == nil { start = fraction }
                let live = WorkspaceSplitGeometry.live(from: from, translation: value.translation.width, width: width)
                let shown = state.dragFraction ?? fraction
                // Onto or off the snap point: the divider jumps, animated as the Mac's side divider's snap.
                if WorkspaceSplitGeometry.isSnapped(live) != WorkspaceSplitGeometry.isSnapped(shown) {
                    if WorkspaceSplitGeometry.isSnapped(live) { snaps += 1 }
                    withAnimation(Motion.dropSlide(reduceMotion: reduceMotion)) { state.dragFraction = live }
                } else {
                    state.dragFraction = live
                }
            }
            .onEnded { value in
                let from = start ?? fraction
                start = nil
                state.dragFraction = nil
                end(WorkspaceSplitGeometry.dragEnd(
                    from: from, translation: value.translation.width, predicted: value.predictedEndTranslation.width,
                    width: width))
            }
    }
}

/// A split's nav bar title area (#1263): the left half's title menu leading, the right half's leading at the divider, so
/// each half of the bar belongs to its pane and follows the divider; each half's controls (#1264) trailing in it.
/// Positions in window points (`WorkspaceViewState`).
private struct SplitTitleBar<Left: View, LeftControls: View, Right: View, RightControls: View, Toggle: View>: View {
    let state: WorkspaceViewState
    /// Where the right half ends, in window points (`WorkspaceSplitGeometry.rightHalfEnd`): the right pane's edge, or
    /// before an open Duo's status bar.
    let rightEnd: Double
    @ViewBuilder let left: Left
    @ViewBuilder let leftControls: LeftControls
    @ViewBuilder let right: Right
    @ViewBuilder let rightControls: RightControls
    /// ◫, drawn until the halves are measured and then while the right half has room for it (`showsToggle`).
    @ViewBuilder let toggle: Toggle

    /// Each half's controls' width: its title gets the rest.
    @State private var leftControlsWidth = 0.0
    @State private var rightControlsWidth = 0.0
    /// The right half's controls without ◫: whether ◫ still fits beside them.
    @State private var rightOwnControlsWidth = 0.0

    /// ◫ while the right title keeps its room (`WorkspaceSplitGeometry.showsSplitToggle`): an open Duo's right half gives
    /// it up, Show Alone in either title menu still ends the split. Always before the halves are measured.
    private var showsToggle: Bool {
        guard measured else { return true }
        return WorkspaceSplitGeometry.showsSplitToggle(
            half: rightWidth, controls: rightOwnControlsWidth, toggle: PaneBarMetrics.control + Spacing.s, gap: 2 * Spacing.s)
    }

    /// The halves are measured: before that the left half has no width and its controls would draw over the right one.
    private var measured: Bool { state.dividerX > state.titleAreaMinX && rightEnd > state.dividerX }

    /// Each side of the divider keeps this much bar: the left half's controls end, the right half's title begins.
    private static var dividerGap: Double { Spacing.xl }

    private var leftWidth: Double { max(0, state.dividerX - state.titleAreaMinX - Self.dividerGap) }

    /// From after the divider's gap to `rightEnd`: an explicit width, as the left half's, so the controls (◫ last) trail
    /// in it (#1284). A principal item is offered only its ideal width: a `maxWidth: .infinity` half drew its controls
    /// right after its title.
    private var rightWidth: Double {
        max(0, rightEnd - state.dividerX - Self.dividerGap)
    }

    /// Nil (unbounded) until the half is measured: a 0 pt title could stay blank in the bar.
    private func titleWidth(_ width: Double, controls: Double) -> Double? {
        guard measured, width > 0 else { return nil }
        // Two gaps: title | spacer | controls in an HStack spaced `Spacing.s`.
        return WorkspaceSplitGeometry.titleWidth(half: width, controls: controls, gap: 2 * Spacing.s)
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                left.layoutPriority(-1)
                    .environment(\.paneTitleMaxWidth, titleWidth(leftWidth, controls: leftControlsWidth))
                Spacer(minLength: 0)
                if measured {
                    // A container, so a half without controls measures 0.
                    HStack(spacing: 0) { leftControls }
                        .onGeometryChange(for: Double.self) { $0.size.width } action: { leftControlsWidth = $0 }
                        .onDisappear { leftControlsWidth = 0 }
                }
            }
            .frame(width: leftWidth, alignment: .leading)
            HStack(spacing: Spacing.s) {
                right.layoutPriority(-1)
                    .environment(\.paneTitleMaxWidth, titleWidth(rightWidth, controls: rightControlsWidth))
                Spacer(minLength: 0)
                // A container, so a half without controls measures 0.
                HStack(spacing: Spacing.s) {
                    if measured {
                        HStack(spacing: 0) { rightControls }
                            .onGeometryChange(for: Double.self) { $0.size.width } action: { rightOwnControlsWidth = $0 }
                            .onDisappear { rightOwnControlsWidth = 0 }
                    }
                    if showsToggle { toggle }
                }
                .onGeometryChange(for: Double.self) { $0.size.width } action: { rightControlsWidth = $0 }
                .onDisappear { rightControlsWidth = 0 }
            }
            .frame(width: measured ? rightWidth : nil, alignment: .leading)
            // The left half stops `dividerGap` before the divider: the right title starts as far after it.
            .padding(.leading, 2 * Self.dividerGap)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { $0.frame(in: .global).minX } action: { state.titleAreaMinX = $0 }
    }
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

/// A Settings tab (the Mac opens one): project settings are a page of the Settings sheet here.
private struct ProjectSettingsPointer: View {
    let open: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Project Settings", systemImage: "gearshape")
        } description: {
            Text("On this device, project settings open in a sheet.")
        } actions: {
            Button("Open Project Settings", action: open)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("workspace.projectSettings")
        }
        .emptyStateFill()
    }
}

/// A session whose every tab was closed, its agents' too (ADR 0056).
private struct NoTabsView: View {
    let kinds: [NewTabKind]
    let actions: WorkspaceActions
    @Environment(\.agentPages) private var agentPages

    var body: some View {
        ContentUnavailableView {
            Label("No tabs open", systemImage: "rectangle.stack")
        } description: {
            Text("Every tab of this session was closed.")
        } actions: {
            if let agentPages {
                Button("New Agent", systemImage: "sparkles") { agentPages.new() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("workspace.empty.newAgent")
            }
            NewTabMenu(kinds: kinds, actions: actions)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("workspace.empty.newTab")
        }
        .emptyStateFill()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.empty")
    }
}

/// The window's room for a top bar (iOS 27.1 `UIView.LayoutRegion.bar`): `onChange` gets the x where its content must
/// stop, in window points (an open Duo's status bar at the top trailing corner: 134 pt short of the edge). Read again on
/// every layout and safe-area change (rotation, fold), sent only when it changes; nothing before iOS 27.1.
private struct BarRegionReader: UIViewRepresentable {
    let onChange: @MainActor (Double) -> Void

    func makeUIView(context: Context) -> ReaderView { ReaderView() }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
        view.report()
    }

    final class ReaderView: UIView {
        var onChange: (@MainActor (Double) -> Void)?
        /// The last value sent: a body pass or layout that changes nothing sends nothing.
        private var reported: Double?

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        func report() {
            guard let window, #available(iOS 27.1, *) else { return }
            let inset = window.edgeInsets(for: .bar(onEdge: UIRectEdge.top, extent: PaneBarMetrics.control)).right
            // In window points, as the panes' `.global` frames: never a width measured in another space.
            let maxX = Double(window.bounds.width - inset)
            guard maxX != reported else { return }
            reported = maxX
            // Not during an update pass: the value feeds the bar SwiftUI is laying out.
            Task { @MainActor [onChange] in onChange?(maxX) }
        }
    }
}
