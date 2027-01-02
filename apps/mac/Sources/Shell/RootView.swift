import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @SceneStorage("windowState") private var storedState = ""
    @SceneStorage("windowID") private var storedWindowID = ""
    @State private var scene = SceneModel()

    /// The scope of the host this window shows (This Mac unless the window selected a known remote).
    private var host: HostScope { app.shownScope(for: scene.selectedHost) }

    var body: some View {
        let host = self.host
        ShellSplit(scene: scene) {
            SidebarView(scene: scene, host: host)
        } detail: {
            // Outside the detail's `.id`: the window's notices (#1513) and the restart popover hanging from one stay.
            NoticedDetail(scene: scene, host: host) {
                // Keyed on the scope: a rebuilt scope (new store) or a fallback to This Mac tears the detail down.
                DetailView(scene: scene, host: host)
                    .id(ObjectIdentifier(host))
            }
        }
        .readsWindowCorners()
        // The window chrome (#1501, #1560): one surface behind the sidebar, the toolbar and the workspace's gutters, the
        // region cards floating on it. Behind the shell, never inside the workspace: AppKit sends a drag to the topmost
        // NSView under the pointer, and one under the (layer-drawn) tab bars took their drops.
        .background { WindowChrome().ignoresSafeArea().accessibilityHidden(true) }
        // One sheet per window (`SceneModel.sheet`): This Mac's pairing request first, whatever host the window shows
        // (only the window that has it: `AppModel.pairingPrompt(for:)`), then a trust review, then Add Host. The
        // pairing sheet goes when the request does (approved, denied or expired, here or elsewhere) or is set aside.
        .sheet(item: sheetBinding) { sheet in
            switch sheet {
            case .pairing(let model):
                PairingPromptSheet(
                    model: model,
                    onDismiss: { app.dismissPairing(model.info.id) },
                    onLapse: { app.pairingLapsed(model.info.id) }
                )
            case .trustReview(let review):
                TrustReviewSheet(
                    status: review.status, changedWhileReviewing: review.changedWhileReviewing, sessionID: review.sessionID,
                    scene: scene, host: host
                )
            case .addHost:
                AddHostSheet(scene: scene)
            case .diskReclaim(let model):
                DiskReclaimSheet(model: model) { scene.diskReclaim = nil }
            case .cleanupRules(let model):
                CleanupRulesSheet(model: model) { if scene.cleanupRules === model { scene.cleanupRules = nil } }
            case .saveCopy(let request):
                SaveCopySheet(model: request.model, saved: { path in savedCopy(path, of: request) }, cancel: { scene.saveCopy = nil })
            case .panelCompare(let model):
                PanelCompareSheet(model: model) { _ in if scene.panelCompare === model { scene.panelCompare = nil } }
            case .panelSettings(let model):
                PanelSettingsSheet(model: model) { if scene.panelSettings === model { scene.panelSettings = nil } }
            case .spaceForm(let request):
                SpaceFormSheet(request: request, scene: scene, host: host)
            case .removeSpace(let space):
                RemoveSpaceSheet(space: space, scene: scene, host: host)
            case .mergeQueueLog(let request):
                MergeQueueLogSheet(request: request, scene: scene, store: host.store) { [app, ref = host.ref] job in
                    app.openSlotJob(SlotJobWindowID(host: ref, jobID: job))
                }
            case .personApproval(let model):
                PersonApprovalSheet(model: model)
            }
        }
        .environment(scene)
        // The toolbar's and the regions' + (#1428, #1509): this window's palette in the Open… scope, aimed at `destination`.
        .environment(\.openTabPalette, OpenTabPalette { [app, scene, openWindow, openSettings] destination in
            let target = MacCommandTarget(app: app, actions: SceneActions.make(app: app, scene: scene), openWindow: openWindow) { openSettings() }
            PaletteLauncher.toggle(
                app: app, scene: scene, window: nil, target: target, scope: OpenPalettePlugin.scope.id,
                destination: destination
            )
        })
        .focusedSceneValue(\.sceneModel, scene)
        // Lets the app open a window when every window was closed (a notification click, a session link).
        .onAppear { app.openMainWindow = { [openWindow] in openWindow(id: "main") } }
        .task {
            // A restored host that was removed meanwhile falls back to This Mac; then the sessions of the host shown
            // (only once that host is connected: until then its sessions are unknown).
            // A window with no `@SceneStorage` (the app was force-killed) restores from `WindowStateStore`'s copy.
            // A re-run keeps its id and takes the copy: `@SceneStorage` gets each string only after its write.
            let resolved = scene.windowID.map {
                WindowStateStore.Resolved(id: $0, state: app.windows.state(for: $0) ?? storedState)
            }
                ?? app.windows.resolve(storedID: storedWindowID, storedState: storedState)
            scene.windowID = resolved.id
            storedWindowID = resolved.id.uuidString
            scene.restore(from: resolved.state, knownHosts: app.knownHostRefs) { ref in
                guard let store = app.scope(for: ref)?.store, case .connected = store.connection else { return nil }
                return store.sessions
            }
            // A window the palette opened for a session (#865) shows it over what it restored.
            if let target = app.takeNewWindowSelection() { scene.show(target) }
        }
        .background { SceneSideEffects(scene: scene, app: app, host: host, storedState: $storedState) }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { scene.errorMessage = nil }
        } message: {
            Text(scene.errorMessage ?? "")
        }
        .alert(
            Text(scene.closeConfirmation?.title ?? ""), isPresented: closeBinding, presenting: scene.closeConfirmation
        ) { confirmation in
            Button(confirmation.confirmLabel, role: .destructive) {
                scene.closeConfirmation = nil
                // Looked up again: the tab bar's copy of the session may be stale by now.
                guard let session = host.store.session(confirmation.sessionID) else { return }
                let actions = WorkspaceActions(store: host.store, scene: scene)
                Task { await actions.close(confirmation.surface, stoppingWork: true, in: session) }
            }
            .accessibilityIdentifier("tab-close-confirm")
            Button("Cancel", role: .cancel) { scene.closeConfirmation = nil }
                .accessibilityIdentifier("tab-close-cancel")
        } message: { confirmation in
            Text(confirmation.message)
        }
        // An Archive the daemon refused `workRunning` (#836); Archive stops that work (`stopWork`, never `force`). Acts on
        // the host the window shows.
        .confirmationDialog(SessionControls.runningWorkTitle, item: $scene.confirmingArchive) { pending in
            // One choice (#749): a pooled worktree goes back to the pool, a legacy one is kept (Remove Project deletes it).
            Button("Archive") { answerArchive(.stopWork, session: pending.session, flow: pending.flow) }
                .accessibilityIdentifier("archive-running-confirm")
        } message: { pending in
            Text(SessionControls.runningWorkMessage(pending.session))
        }
        // One alert per question (#1269): the second can come while the first still dismisses.
        .modifier(ChildArchiveAlert(kind: .unfinishedChildren, scene: scene) { answer, pending in
            answerArchive(answer, session: pending.session, flow: pending.flow)
        })
        .modifier(ChildArchiveAlert(kind: .childrenWouldLoseWork, scene: scene) { answer, pending in
            answerArchive(answer, session: pending.session, flow: pending.flow)
        })
        .modifier(QueuedArchiveAlert(asksChildren: false, scene: scene) { choice, pending in
            let actions = WorkspaceActions(store: host.store, scene: scene)
            Task { await actions.answer(choice, pending) }
        })
        .modifier(QueuedArchiveAlert(asksChildren: true, scene: scene) { choice, pending in
            let actions = WorkspaceActions(store: host.store, scene: scene)
            Task { await actions.answer(choice, pending) }
        })
        // Detach a child session from its parent (#704): always asked, from the row menu or a drag out of its run.
        .confirmationDialog(
            scene.confirmingDetach?.title ?? "", isPresented: detachBinding, titleVisibility: .visible, presenting: scene.confirmingDetach
        ) { confirmation in
            Button("Detach", role: .destructive) { detach(confirmation) }
                .accessibilityIdentifier("detach-confirm")
            Button("Cancel", role: .cancel) { scene.confirmingDetach = nil }
                .accessibilityIdentifier("detach-cancel")
        } message: { confirmation in
            Text(confirmation.message)
        }
        .modifier(ArchiveRefusalAlert(scene: scene) { pending in
            answerArchive(.force, session: pending.session, flow: pending.flow)
        })
        // Another account for a started session (sidebar Account menu, limit banner): acts on the window's host.
        // A fixed title: `confirmingAccountSwitch` is nil before the dismissal finishes; the account is in the message.
        .alert("Switch Account?", isPresented: accountSwitchBinding, presenting: scene.confirmingAccountSwitch) { pending in
            Button("Switch and Start New", role: .destructive) {
                scene.confirmingAccountSwitch = nil
                SessionAccountMenu.confirmSwitch(pending, store: host.store, scene: scene)
            }
            .accessibilityIdentifier("account-switch-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("account-switch-cancel")
        } message: { pending in
            Text("Switch to \(pending.accountName)? This ends the current conversation; it can't continue on another account. The next prompt starts a new one.")
        }
        // Remove Project… (header menu, Settings): acts on the window's host. Forces only the work the dialog names. Each
        // button clears the request before starting it (the dialog can't be answered twice); Cancel sends nothing.
        .confirmationDialog(
            Text(scene.confirmingRemoveProject?.title ?? ""), isPresented: removeProjectBinding, titleVisibility: .visible,
            presenting: scene.confirmingRemoveProject
        ) { confirmation in
            Button("Remove", role: .destructive) { removeProject(confirmation, removeWorktrees: false) }
                .accessibilityIdentifier("remove-project-confirm")
            if confirmation.hasOwnedWorktrees {
                Button("Remove and Delete Worktrees", role: .destructive) { removeProject(confirmation, removeWorktrees: true) }
                    .accessibilityIdentifier("remove-project-confirm-worktrees")
            }
            Button("Cancel", role: .cancel) { scene.confirmingRemoveProject = nil }
                .accessibilityIdentifier("remove-project-cancel")
        } message: { confirmation in
            Text(confirmation.message)
        }
        .alert(Text(scene.removeProjectKept?.title ?? ""), isPresented: removeProjectKeptBinding, presenting: scene.removeProjectKept) { _ in
            Button("OK") { scene.removeProjectKept = nil }
                .accessibilityIdentifier("remove-project-kept")
        } message: { kept in
            Text(kept.message)
        }
        // Reset to Bundled… (a panel tab's menu, #1430).
        .confirmationDialog(
            Text(verbatim: PanelSettingsPresentation.resetTitle(scene.confirmingPanelReset ?? "")), isPresented: panelResetBinding,
            titleVisibility: .visible, presenting: scene.confirmingPanelReset
        ) { panel in
            Button("Reset to Bundled", role: .destructive) { resetPanel(panel) }.accessibilityIdentifier("panel-reset-confirm")
            Button("Cancel", role: .cancel) { scene.confirmingPanelReset = nil }
        } message: { _ in
            Text(verbatim: PanelSettingsPresentation.resetMessage)
        }
        .providerLossAlert(scene: scene, app: app)
    }

    private var panelResetBinding: Binding<Bool> {
        Binding(get: { scene.confirmingPanelReset != nil }, set: { if !$0 { scene.confirmingPanelReset = nil } })
    }

    private func resetPanel(_ panel: String) {
        scene.confirmingPanelReset = nil
        let store = host.store
        Task {
            do { try await store.resetPanelToBundled(panel) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    private var detachBinding: Binding<Bool> {
        Binding(get: { scene.confirmingDetach != nil }, set: { if !$0 { scene.confirmingDetach = nil } })
    }

    /// Clears the question first (the dialog closes at once, can't be answered twice); a refusal shows in the alert.
    private func detach(_ confirmation: DetachConfirmation) {
        scene.confirmingDetach = nil
        let store = host.store
        Task {
            do { try await store.detachSession(confirmation) } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    /// An archive question's answer (#1268): added to the request so far and sent again.
    private func answerArchive(_ answer: ArchiveFlow.Answer, session: Session, flow: ArchiveFlow) {
        let actions = WorkspaceActions(store: host.store, scene: scene)
        Task { await actions.answer(answer, session: session, flow: flow) }
    }

    /// Clears the request first (synchronously, before the request starts): the dialog closes at once and can't be
    /// answered twice. No guard on the request still being set: the dismissal may clear it before the action runs.
    private func removeProject(_ confirmation: RemoveProjectConfirmation, removeWorktrees: Bool) {
        scene.confirmingRemoveProject = nil
        let actions = WorkspaceActions(store: host.store, scene: scene)
        Task { await actions.removeProject(confirmation, removeWorktrees: removeWorktrees) }
    }

    /// The copy is written (#1175): the sheet goes, the copy opens in a preview tab of its session (editable: a new
    /// workspace file).
    private func savedCopy(_ path: String, of request: SceneModel.SaveCopyRequest) {
        // Only the sheet still shown: a request that went (its session or host gone) opens nothing.
        guard scene.saveCopy?.id == request.id else { return }
        scene.saveCopy = nil
        guard let session = host.store.session(request.session) else { return }
        Task { await WorkspaceActions(store: host.store, scene: scene).openPreview(path: path, in: session) }
    }

    /// A sheet dismissing itself clears its own request; the pairing prompt closes only when the request goes or is
    /// set aside, never by writing the binding.
    private var sheetBinding: Binding<WindowSheetItem?> {
        Binding(
            get: {
                let pairing = app.pairingPrompt(for: scene.id)
                switch scene.sheet(pairing: pairing != nil) {
                case .pairing: return pairing.map(WindowSheetItem.pairing)
                case .trustReview: return scene.trustReview.map(WindowSheetItem.trustReview)
                case .diskReclaim: return scene.diskReclaim.map(WindowSheetItem.diskReclaim)
                case .cleanupRules: return scene.cleanupRules.map(WindowSheetItem.cleanupRules)
                case .saveCopy: return scene.saveCopy.map(WindowSheetItem.saveCopy)
                case .panelCompare: return scene.panelCompare.map(WindowSheetItem.panelCompare)
                case .panelSettings: return scene.panelSettings.map(WindowSheetItem.panelSettings)
                case .spaceForm: return scene.spaceForm.map(WindowSheetItem.spaceForm)
                case .removeSpace: return scene.removingSpace.map(WindowSheetItem.removeSpace)
                case .mergeQueueLog: return scene.mergeQueueLog.map(WindowSheetItem.mergeQueueLog)
                case .addHost: return .addHost
                // Last: never over another sheet (they wait behind them, kept by `SceneSideEffects`).
                case nil: return personApprovalItem
                }
            },
            set: { item in
                guard item == nil else { return }
                switch scene.sheet(pairing: app.pairingPrompt(for: scene.id) != nil) {
                case .trustReview: scene.trustReview = nil
                case .diskReclaim: scene.diskReclaim = nil
                case .cleanupRules: scene.cleanupRules = nil
                case .saveCopy: scene.saveCopy = nil
                case .panelCompare: scene.panelCompare = nil
                case .panelSettings: scene.panelSettings = nil
                case .spaceForm: scene.spaceForm = nil
                case .removeSpace: scene.removingSpace = nil
                case .mergeQueueLog: scene.mergeQueueLog = nil
                case .addHost: scene.showsAddHost = false
                case .pairing, nil: break
                }
            }
        )
    }

    /// The person approval this window presents, if it is still pending on the host the window shows (#492).
    private var personApprovalItem: WindowSheetItem? {
        guard let id = scene.personApprovalID,
              let request = host.store.pendingPersonApprovals.first(where: { $0.id == id }) else { return nil }
        let store = host.store
        let hostName = host.ref == .local ? nil : app.hosts.connection(for: host.ref)?.name
        return .personApproval(scene.personApprovalModel(for: request) {
            PersonApprovalSheetModel(request: request, hostName: hostName) { id, allow in
                try await store.answerPersonApproval(id, allow: allow)
            }
        })
    }

    private var closeBinding: Binding<Bool> {
        Binding(get: { scene.closeConfirmation != nil }, set: { if !$0 { scene.closeConfirmation = nil } })
    }

    private var accountSwitchBinding: Binding<Bool> {
        Binding(get: { scene.confirmingAccountSwitch != nil }, set: { if !$0 { scene.confirmingAccountSwitch = nil } })
    }

    private var removeProjectBinding: Binding<Bool> {
        Binding(get: { scene.confirmingRemoveProject != nil }, set: { if !$0 { scene.confirmingRemoveProject = nil } })
    }

    private var removeProjectKeptBinding: Binding<Bool> {
        Binding(get: { scene.removeProjectKept != nil }, set: { if !$0 { scene.removeProjectKept = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { scene.errorMessage != nil }, set: { if !$0 { scene.errorMessage = nil } })
    }
}

/// Saves the window's state on every change. The only reader of the whole `scene.state` (#632): its body re-runs on any
/// state write, so it reads nothing else.
private struct ScenePersistence: View {
    let scene: SceneModel
    let app: AppModel
    @Binding var storedState: String

    var body: some View {
        Color.clear
            // Compared by value; encoding and the file write happen off the main thread, debounced (#631), and the
            // encoded string comes back for `@SceneStorage`.
            .onChange(of: scene.state) { _, state in
                guard let id = scene.windowID else { return }
                app.windows.save(state, for: id) { [$storedState] encoded in $storedState.wrappedValue = encoded }
            }
    }
}

/// Side effects of the shown host's sidebar (#632): its body builds a `SidebarModel` for the session order, so it
/// re-runs only when the sidebar's rows or the collapsed groups change, never on other window or store writes.
private struct SidebarSideEffects: View {
    let scene: SceneModel
    let host: HostScope

    private var sessionOrder: [SidebarModel.QuickSwitchItem] {
        let store = host.store
        return SidebarModel(
            projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar,
            collapsedGroups: scene.collapsedGroupIDs, collapsedProjects: scene.collapsedProjectIDs,
            collapsedParents: scene.collapsedParentIDs, space: scene.shownSpace(in: store.sidebar)
        ).sessionOrder
    }

    var body: some View {
        Color.clear
            .background { SelectionExpander(scene: scene, host: host) }
            .background { SpaceFollower(scene: scene, host: host) }
            .background { ArchiveLanding(scene: scene, host: host) }
            // The Session menu follows `scene`'s copy only, set when the items change.
            .onChange(of: sessionOrder, initial: true) { _, items in scene.setSessionOrder(items) }
            // A group deleted here or by another client: its collapse key goes (only from a connected layout).
            .onChange(of: host.store.sidebar.groupIDs) { _, groups in
                guard case .connected = host.store.connection else { return }
                scene.reconcile(withGroups: groups)
            }
    }
}

/// Keeps the window's space on what is open (#1580): after every change of selection, when the selected session first
/// appears, and when the layout changes (its project moved, a space was deleted).
private struct SpaceFollower: View {
    let scene: SceneModel
    let host: HostScope
    /// The last connected layout, and the store it is of: a reconnect compares with it, another host doesn't.
    @State private var last: Watch?

    private struct Watch: Equatable {
        let store: ObjectIdentifier
        let layout: SidebarLayout
        let isConnected: Bool

        @MainActor init(_ store: DaemonStore) {
            self.store = ObjectIdentifier(store)
            layout = store.sidebar
            if case .connected = store.connection { isConnected = true } else { isConnected = false }
        }
    }

    private struct Anchor: Equatable {
        let selection: SceneSelection?
        let isKnown: Bool
    }

    private var anchor: Anchor {
        let selection = scene.selection
        let known = if case .session(let id)? = selection { host.store.session(id) != nil } else { true }
        return Anchor(selection: selection, isKnown: known)
    }

    var body: some View {
        Color.clear
            .onChange(of: Watch(host.store), initial: true) { _, watch in
                guard watch.isConnected else { return }
                scene.spacesChanged(in: host.store, was: last?.store == watch.store ? last?.layout : nil)
                last = watch
            }
            .onChange(of: anchor, initial: true) { _, anchor in
                if anchor.isKnown { scene.showSpaceOfSelection(in: host.store) }
            }
    }
}

/// A session archived anywhere (#1381: another client or window) moves this window off it (`SceneModel.landOnArchived`).
/// Compared with the last connected read, so a reconnect's Welcome catches what was archived meanwhile.
private struct ArchiveLanding: View {
    let scene: SceneModel
    let host: HostScope
    @State private var lastConnected: ArchiveWatch?

    var body: some View {
        Color.clear
            .onChange(of: ArchiveWatch(host.store), initial: true) { _, watch in
                guard watch.isConnected else { return }
                if let old = lastConnected { scene.landOnArchived(watch, since: old, in: host.store) }
                lastConnected = watch
            }
    }
}

/// Reports what this window shows (`viewed`) with the agents whose tabs are on screen. Its own view: it reads the shown
/// session, which every upsert of it wakes.
private struct ViewedReporter: View {
    let app: AppModel
    let scene: SceneModel
    let host: HostScope
    let viewed: HostSession?

    private struct Shown: Equatable {
        let session: HostSession?
        let agents: Set<AgentID>
    }

    private var shown: Shown {
        let session = viewed.flatMap { host.store.session($0.session) }
        return Shown(session: viewed, agents: session.map { $0.shownAgents(selection: scene.selection(in: $0)) } ?? [])
    }

    var body: some View {
        Color.clear.onChange(of: shown, initial: true) { _, shown in app.setViewing(scene.id, shown.session, agents: shown.agents) }
    }
}

/// Reports what this window shows while it is on screen (`AppModel.setOnScreen`), panel tabs included. Its own view, as
/// `ViewedReporter`: it reads the session, which every upsert of it wakes.
private struct OnScreenReporter: View {
    let app: AppModel
    let scene: SceneModel
    let host: HostScope
    let onScreen: HostSession?

    private struct Shown: Equatable {
        let session: HostSession?
        let panelTabs: Set<PanelTabID>
    }

    private var shown: Shown {
        let session = onScreen.flatMap { host.store.session($0.session) }
        return Shown(session: onScreen, panelTabs: session.map { $0.shownPanelTabs(selection: scene.selection(in: $0)) } ?? [])
    }

    var body: some View {
        Color.clear.onChange(of: shown, initial: true) { _, shown in app.setOnScreen(scene.id, shown.session, panelTabs: shown.panelTabs) }
    }
}

/// A session that gets selected (a click, a notification, a restore, a new session) is never left hidden inside a
/// collapsed group: its group expands. Its own view: it reads the selected session, which every upsert of it wakes.
private struct SelectionExpander: View {
    let scene: SceneModel
    let host: HostScope

    /// The selected session once its project is known: changes when the selection does or when it first resolves
    /// (a restored selection before the connect), never when a group is collapsed by hand.
    private var selectionAnchor: ShownSessionAnchor {
        ShownSessionAnchor(selected: scene.selectedSessionID) { host.store.session($0) != nil }
    }

    /// A selected project's group (#892).
    private var projectAnchor: ShownProjectAnchor {
        ShownProjectAnchor(selected: scene.selectedProjectID, in: host.store.sidebar)
    }

    var body: some View {
        Color.clear
            .onChange(of: selectionAnchor, initial: true) { _, anchor in
                guard anchor.resolved, let id = anchor.session, let session = host.store.session(id) else { return }
                scene.expandGroup(containing: session, in: host.store.sidebar, projects: host.store.projects)
            }
            // A workspace (ADR 0067), however it was selected: its project shows.
            .onChange(of: scene.selectedSessionID.flatMap(host.store.workspaceProject(of:)), initial: true) { _, project in
                if project != nil { scene.reconcile(withProjects: host.store.projects) }
            }
            .onChange(of: projectAnchor, initial: true) { _, anchor in
                guard let project = anchor.project, anchor.group != nil else { return }
                scene.expandGroup(containing: project, in: host.store.sidebar, projects: host.store.projects)
            }
    }
}

/// `onChange` side effects in their own view, so the dependencies they read don't re-run `RootView`'s body. The
/// whole-state save and the sidebar's effects are separate views (`ScenePersistence`, `SidebarSideEffects`, #632).
private struct SceneSideEffects: View {
    let scene: SceneModel
    let app: AppModel
    let host: HostScope
    @Binding var storedState: String
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.openSettings) private var openSettings
    /// The window is on screen (#728): its session's git summary refreshes first.
    @State private var onScreen = false

    var body: some View {
        Color.clear
            .background { WindowOnScreenReader { onScreen = $0 } }
            .background { ScenePersistence(scene: scene, app: app, storedState: $storedState) }
            .background { SidebarSideEffects(scene: scene, host: host) }
            // A removed selected host falls back to This Mac (nothing selected).
            .onChange(of: app.knownHostRefs) { _, known in scene.reconcile(withHosts: known) }
            // Keyed on the store too: switching between two connected hosts reconciles the new host's sessions and
            // refreshes its trust, like a (re)connect does.
            .onChange(of: ShownStore(host.store), initial: true) { _, shown in
                if case .connected = shown.connection {
                    scene.reconcile(withProjects: host.store.projects)
                    scene.reconcile(with: host.store.sessions)
                    scene.reconcile(withGroups: host.store.sidebar.groupIDs)
                    Task { await host.trust.refreshAll() }
                }
            }
            // A project removed here or by another window/client: drop what this window still holds for it, reconcile.
            .onChange(of: StoreMembership(host.store)) { _, membership in
                guard membership.isConnected else { return }
                scene.projectsChanged(host.store.projects, sessions: host.store.sessions)
            }
            .onChange(of: scene.sessionIDOnScreen(in: host.store)) { _, id in
                // The connection change covers the first read; here only the newly selected session's project.
                if let project = id.flatMap({ host.store.session($0)?.projectID }) {
                    Task { await host.trust.refresh(project) }
                }
            }
            .onChange(of: appearsActive) { _, active in
                guard active else { return }
                app.mainWindowHost = scene.selectedHost
                Task { await host.trust.refreshAll() }
                app.refreshLaunchState()
                consumePendingSelection()
                consumePendingHostSelection()
                consumeAddHostRequest()
                consumePendingInvitation()
                consumePendingRemote()
                consumePendingLink()
                consumeQueueSimulator()
                consumeProviderLoss()
            }
            .onChange(of: scene.selectedHost, initial: true) { _, selected in
                if appearsActive { app.mainWindowHost = selected }
            }
            .onChange(of: app.pendingSelection, initial: true) { consumePendingSelection() }
            .onChange(of: app.pendingHostSelection, initial: true) { consumePendingHostSelection() }
            .onChange(of: app.addHostRequest, initial: true) { consumeAddHostRequest() }
            .onChange(of: app.pendingInvitation, initial: true) { consumePendingInvitation() }
            .onChange(of: app.pendingRemote, initial: true) { consumePendingRemote() }
            .onChange(of: app.pendingLinkTarget, initial: true) { consumePendingLink() }
            .onChange(of: app.routes.queueSimulator, initial: true) { consumeQueueSimulator() }
            .onChange(of: scene.hasOtherPresentation) {
                consumePendingInvitation()
                consumePendingRemote()
                consumePendingLink()
                consumeQueueSimulator()
                consumeProviderLoss()
            }
            .onChange(of: app.providerLosses, initial: true) { consumeProviderLoss() }
            // Every way into New Session (#866) opens this window's palette on its draft.
            .onChange(of: scene.newSessionRequest) { _, request in
                guard request != nil, let request = scene.takeNewSessionRequest() else { return }
                var window: NSWindow?
                if request.issue != nil {
                    // An issue's title took a moment (#1617): this window's palette, whichever is key by now, and never in
                    // place of one the person opened since. A window without a session has no regions: a link to an issue
                    // came to the active one.
                    window = scene.regionFocus?.window ?? PaletteLauncher.paletteParent(nil)
                    guard let window, PalettePresenter.shared.model(over: window) == nil else { return }
                }
                PaletteLauncher.openNewSession(request, app: app, scene: scene, window: window) { openSettings() }
            }
            // Rename Session (#867): the same palette, on the step.
            .onChange(of: scene.renameRequest) { _, request in
                guard request != nil, let id = scene.takeRenameRequest() else { return }
                PaletteLauncher.openRename(id, app: app, scene: scene, window: nil)
            }
            // Rename Agent (#1454): the same palette, on its page.
            .onChange(of: scene.agentRenameRequest) { _, request in
                guard let request else { return }
                scene.agentRenameRequest = nil
                PaletteLauncher.openRename(agent: request, app: app, scene: scene, window: nil)
            }
            // Fork from Here (#147, #917): the same palette, on the Fork Session step at that reply.
            .onChange(of: scene.forkRequest) { _, request in
                guard request != nil, let request = scene.takeForkRequest() else { return }
                PaletteLauncher.openFork(request, app: app, scene: scene, window: nil)
            }
            // Add Project (#916): the same palette, on the step.
            .onChange(of: scene.addProjectRequest) { _, request in
                guard request != nil, let request = scene.takeAddProjectRequest() else { return }
                PaletteLauncher.openAddProject(group: request.group, clone: request.clone, app: app, scene: scene, window: nil)
            }
            .onChange(of: app.detachedAddHostOpen) { consumePendingInvitation() }
            .background { ViewedReporter(app: app, scene: scene, host: host, viewed: viewed) }
            .background { OnScreenReporter(app: app, scene: scene, host: host, onScreen: shownOnScreen) }
            // Daemon reveals (#67): one-shot, every window showing the session selects the tab; focus, window order,
            // activation and the shown session never change (`SceneModel.reveal`).
            .task(id: RevealSource(host: host.ref, store: ObjectIdentifier(host.store))) {
                let store = host.store
                let ref = host.ref
                for await reveal in store.layoutReveals() { scene.reveal(reveal, on: ref, in: store) }
            }
            // The oldest pending person approval of the shown host, in the active window once nothing else is up (#492).
            .onChange(of: personApprovalChoice, initial: true) { _, id in
                if scene.personApprovalID != id { scene.personApprovalID = id }
            }
            .onChange(of: personApprovalReport, initial: true) { _, report in
                app.personApprovalWindowChanged(scene.id, report)
            }
            .onChange(of: pairingReport, initial: true) { _, report in
                app.pairingWindowChanged(scene.id, active: report.active, canPresent: report.canPresent)
            }
            .onDisappear {
                if !app.isTerminating, let id = scene.windowID { app.windows.remove(id) }
                app.setViewing(scene.id, nil)
                app.setOnScreen(scene.id, nil)
                app.pairingWindowClosed(scene.id)
                app.personApprovalWindowClosed(scene.id)
            }
    }

    /// What this window actually shows: the shown host (This Mac when the selected one isn't known) and its session,
    /// nothing while that host's state replaces its sessions.
    private var viewed: HostSession? {
        SceneModel.viewed(
            active: appearsActive, host: host.ref, selected: scene.sessionIDOnScreen(in: host.store),
            hostState: HostStateModel(host.connection)
        )
    }

    /// What this window shows while it is on screen, active or not (#728).
    private var shownOnScreen: HostSession? {
        SceneModel.viewed(active: onScreen, host: host.ref, selected: scene.sessionIDOnScreen(in: host.store), hostState: HostStateModel(host.connection))
    }

    /// No pairing prompt, trust review, Add Host, alert or dialog (a presented person approval counts) up in this window.
    private var nothingModalUp: Bool {
        scene.sheet(pairing: app.pairingPrompt(for: scene.id) != nil) == nil && !scene.hasOtherPresentation
    }

    /// Whether this window may take a new person approval now: nothing modal up.
    private var personApprovalEligible: Bool { nothingModalUp }

    /// The person approval this window should present (`PersonApprovalPresentation`): only from a connected host (a
    /// disconnected host's list is stale until the next Welcome replays it), never one another window presents.
    private var personApprovalChoice: String? {
        let connected = if case .connected = host.store.connection { true } else { false }
        return PersonApprovalPresentation.choose(
            pending: connected ? host.store.pendingPersonApprovals : [], current: scene.personApprovalID,
            active: appearsActive, eligible: personApprovalEligible, elsewhere: app.personApprovalsPresented(besides: scene.id),
            unverified: host.store.isUnverified
        )
    }

    /// What `AppModel` needs to decide which person approvals need a notification (`PersonApprovalNotices`).
    private var personApprovalReport: PersonApprovalWindow {
        PersonApprovalWindow(
            host: host.ref, active: appearsActive, eligible: personApprovalEligible, presenting: scene.personApprovalID)
    }

    /// Whether this window is the active one and can present the pairing prompt (`SceneModel.canPresentPairing`).
    private var pairingReport: PairingWindowReport {
        let showing = app.pairingPrompt(for: scene.id) != nil
        return PairingWindowReport(active: appearsActive, canPresent: scene.canPresentPairing(showingPairing: showing))
    }

    private func consumeAddHostRequest() {
        guard appearsActive, app.takeAddHostRequest() else { return }
        scene.showsAddHost = true
    }

    /// Like `consumeAddHostRequest`, but taken only while nothing else window-modal is up (`takeInvitation`); the
    /// sheet then still waits behind a pairing prompt or trust review (`SceneModel.sheet`).
    private func consumePendingInvitation() {
        scene.takeInvitation(from: app, active: appearsActive)
    }

    private func consumePendingSelection() {
        let simulator = app.routes.simulator, agent = app.routes.agent
        guard appearsActive, let target = app.takePendingSelection() else { return }
        scene.show(target)
        if let simulator, let store = app.scope(for: target.host)?.store {
            scene.showSimulatorTab(on: simulator, session: target.session, in: store)
        }
        if let agent, let store = app.scope(for: target.host)?.store { showAgent(agent, in: target.session, store: store) }
    }

    /// The tab of the agent a clicked notification is about. A session not mirrored yet (a click that launched the app)
    /// has no layout: remembered, and resolved once it has.
    private func showAgent(_ agent: AgentID, in session: SessionID, store: DaemonStore) {
        guard store.session(session) != nil else { return scene.willOpen(.agent(agent), in: .main, session: session) }
        Task { await WorkspaceActions(store: store, scene: scene).revealAgent(agent, in: session) }
    }

    /// A remote link (#1411): the active window with no sheet up resolves it once the hosts settled, on its palette.
    private func consumePendingRemote() {
        guard appearsActive, !scene.hasOtherPresentation, app.pendingRemote?.ready == true, let remote = app.takePendingRemote() else { return }
        PaletteLauncher.openRemote(remote, app: app, scene: scene, window: nil)
    }

    /// A session or issue link (#1709): the active window with no sheet up, once the link's host is known.
    private func consumePendingLink() {
        guard appearsActive, !scene.hasOtherPresentation, let target = app.takePendingLinkTarget() else { return }
        switch target {
        case .show(let target): scene.show(target)
        case .start(let item):
            // Asked for in the browser just now: it takes the place of a palette left open. That one's draft is kept.
            if let window = scene.regionFocus?.window ?? PaletteLauncher.paletteParent(nil) { PalettePresenter.shared.close(over: window) }
            WorkItemActions.start(item, fromLinkIn: scene, app: app)
        case .nothing: break
        }
    }

    /// A high-CPU notification's simulator (#1573): the active window with no sheet up shows it in This Mac's queue.
    private func consumeQueueSimulator() {
        guard appearsActive, !scene.hasOtherPresentation, let udid = app.routes.takeQueueSimulator() else { return }
        scene.showInBuildQueue(simulator: udid)
    }

    /// A person approval notification's host (#492): the active window shows it, then presents its approval.
    private func consumePendingHostSelection() {
        guard appearsActive, let ref = app.takePendingHostSelection() else { return }
        scene.selectHost(ref)
    }

    /// The next provider loss, in the active window with nothing else up (#235).
    private func consumeProviderLoss() {
        scene.takeProviderLoss(active: appearsActive) { app.takeProviderLoss() }
    }
}

/// The host store a window takes `layout.revealed` from: changes on a host switch or a store replacement, not a reconnect.
private struct RevealSource: Hashable {
    let host: HostRef
    let store: ObjectIdentifier
}

/// The store a window shows and its connection: changes on a (re)connect and on a switch to another host's store.
struct ShownStore: Equatable {
    let store: ObjectIdentifier
    let connection: DaemonStore.Connection

    @MainActor init(_ store: DaemonStore) {
        self.store = ObjectIdentifier(store)
        connection = store.connection
    }
}

/// Which projects and sessions the shown store has (ids only, order ignored): changes when one is added or removed,
/// never on a session's status, name or layout, so `SceneModel.projectsChanged` runs only for membership changes.
struct StoreMembership: Equatable {
    let projects: Set<ProjectID>
    let sessions: Set<SessionID>
    let isConnected: Bool

    init(projects: [Project], sessions: Set<SessionID>, connection: DaemonStore.Connection) {
        self.projects = Set(projects.map(\.id))
        self.sessions = sessions
        if case .connected = connection { isConnected = true } else { isConnected = false }
    }

    /// From `sessionIDs` (#636): a session's update never re-runs the window body for this.
    @MainActor init(_ store: DaemonStore) {
        self.init(projects: store.projects, sessions: store.sessionIDs, connection: store.connection)
    }
}

/// The sheet a window presents. Keyed on what it shows: a new pairing request replaces the prompt, and a trust review
/// that is refreshed in place (`changedWhileReviewing`) keeps its sheet.
private enum WindowSheetItem: Identifiable {
    case pairing(PairingPromptModel)
    case trustReview(SceneModel.TrustReview)
    case addHost
    case diskReclaim(DiskReclaimModel)
    case cleanupRules(CleanupRulesModel)
    case saveCopy(SceneModel.SaveCopyRequest)
    case panelCompare(PanelCompareModel)
    case panelSettings(PanelSettingsSheetModel)
    case spaceForm(SpaceFormRequest)
    case removeSpace(SpaceID)
    case mergeQueueLog(MergeQueueLogRequest)
    case personApproval(PersonApprovalSheetModel)

    var id: String {
        switch self {
        case .pairing(let model): "pairing-\(model.info.id)"
        case .trustReview(let review): "trust-\(review.id.description)"
        case .addHost: "add-host"
        case .diskReclaim(let model): "disk-reclaim-\(model.id)"
        case .cleanupRules(let model): "cleanup-rules-\(model.id)"
        case .saveCopy(let request): "save-copy-\(request.id)"
        case .panelCompare(let model): "panel-compare-\(ObjectIdentifier(model))"
        case .panelSettings(let model): "panel-settings-\(ObjectIdentifier(model))"
        case .spaceForm(let request): "space-form-\(request.id)"
        case .removeSpace(let space): "remove-space-\(space)"
        case .mergeQueueLog(let request): "merge-queue-log-\(request.id)"
        case .personApproval(let model): "person-approval-\(model.request.id)"
        }
    }
}

extension View {
    /// Tells the window this view is presenting something window-modal of its own (an alert, a dialog, a file panel),
    /// so the pairing prompt goes to a window that can show it, or to a notification.
    func reportsPresentation(_ key: String, isPresented: Bool) -> some View {
        modifier(PresentationReporter(key: key, isPresented: isPresented))
    }
}

private struct PresentationReporter: ViewModifier {
    let key: String
    let isPresented: Bool
    @Environment(SceneModel.self) private var scene: SceneModel?

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, presented in scene?.setPresenting(key, presented) }
            .onDisappear { scene?.setPresenting(key, false) }
    }
}

private struct PairingWindowReport: Equatable {
    let active: Bool
    let canPresent: Bool
}

/// The daemon's refusal to archive (#656): title and message per reason (PercolatorUI `ArchiveRefusal`), "Archive
/// Anyway" forces it. Its own modifier: inline, the title overload pushed `RootView.body` past the type checker.
private struct ArchiveRefusalAlert: ViewModifier {
    let scene: SceneModel
    let archiveAnyway: (SceneModel.PendingArchive) -> Void

    func body(content: Content) -> some View {
        // The title outlives the dismissal (`dirtyArchive` is nil first): `archiveRefusalTitle`.
        let presented = Binding(get: { scene.dirtyArchive != nil }, set: { if !$0 { scene.dirtyArchive = nil } })
        content.alert(Text(scene.archiveRefusalTitle), isPresented: presented, presenting: scene.dirtyArchive) { pending in
            Button(pending.refusal.confirmLabel, role: .destructive) { archiveAnyway(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.refusal.message)
        }
    }
}

private extension SidebarLayout {
    /// The layout's groups, in layout order.
    var groupIDs: [GroupID] {
        entries.compactMap { if case .group(let group) = $0 { group.id } else { nil } }
    }
}
