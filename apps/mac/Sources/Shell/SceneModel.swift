import AppKit
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// One window's state: its selection, tab selections and collapsed groups (restored on relaunch), plus transient UI state.
@MainActor @Observable
final class SceneModel {
    /// This window's identity for `AppModel.setViewing`.
    let id = UUID()
    /// What `WindowStateStore` and `@SceneStorage` know this window by; survives a relaunch (`id` does not).
    var windowID: UUID?
    /// What this window restores on relaunch. Only persistence reads it whole (`RootView`'s `ScenePersistence`): a read
    /// observes every write. Views read the projections below, so a write wakes only readers of the part it changed
    /// (#632). An equal write changes nothing and wakes no one.
    var state: ClientSceneState {
        get {
            access(keyPath: \.state)
            return stored
        }
        set {
            let old = stored
            guard newValue != old else { return }
            withMutation(keyPath: \.state) { stored = newValue }
            project(from: old)
        }
    }
    @ObservationIgnored private var stored = ClientSceneState()
    /// `state` without observing it: for what a view takes once (a composer's initial text), so later writes wake no one.
    var unobservedState: ClientSceneState { stored }

    /// `state.collapsedGroupIDs`, kept apart so what builds a `SidebarModel` (the List body, the quick-switch list)
    /// isn't woken by every other `state` write, a selection change above all (#633).
    private(set) var collapsedGroupIDs: Set<GroupID> = []
    /// `state.collapsedProjectIDs` (#894), kept apart like `collapsedGroupIDs`.
    private(set) var collapsedProjectIDs: Set<ProjectID> = []
    /// `state.collapsedParentIDs` (#704), kept apart like `collapsedGroupIDs`.
    private(set) var collapsedParentIDs: Set<SessionID> = []
    /// `state.selectedSession` and `.selectedHost`, kept apart like `collapsedGroupIDs` (#632).
    private var shownSession: SessionID?
    /// `state.selectedProject` (#892), kept apart like `shownSession`.
    private var shownProject: ProjectID?
    private var shownHost: HostRef?
    /// The shown host's stored space (#1580), kept apart like `collapsedGroupIDs`. Read `shownSpace(in:)`.
    private(set) var storedSpace: SpaceID?
    /// The simulator tabs' "Show device frame" switch (`state.simulatorShowsFrame`), kept apart (#632).
    private(set) var simulatorShowsFrame = true
    /// The window's sidebar (#1560, `state.sidebarCollapsed` / `.sidebarWidth` as shown), kept apart.
    private(set) var sidebarCollapsed = false
    private(set) var sidebarWidth = SidebarWidth.standard
    /// `state.canGoBack` / `.canGoForward` (#367), kept apart so the menu items follow these alone, not every `state` write.
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// One observable flag per session (#633): a selection change re-runs only the deselected and selected rows.
    @ObservationIgnored private let selectedFlags = ObservedCells<SessionID, Bool>(empty: false)
    /// The same per project header (#892).
    @ObservationIgnored private let selectedProjectFlags = ObservedCells<ProjectID, Bool>(empty: false)
    /// `state`'s per-session and per-agent entries, one cell per key (#632): a tab choice, focus change, draft edit or
    /// Files change wakes only readers of that session or agent. Keyed like `ClientSceneState`'s dictionaries.
    @ObservationIgnored private let tabSelections = ObservedCells<String, SurfaceSelection?>(empty: nil)
    @ObservationIgnored private let focuses = ObservedCells<String, Surface?>(empty: nil)
    @ObservationIgnored private let drafts = ObservedCells<String, String?>(empty: nil)
    @ObservationIgnored private let attachments = ObservedCells<String, ComposerAttachments?>(empty: nil)
    @ObservationIgnored private let files = ObservedCells<String, FilesViewState?>(empty: nil)

    /// Pushes what changed since `old` into the projections; an unchanged part writes nothing. Each step reads `stored`
    /// afresh: a write made by an observer of an earlier cell (synchronously, inside this) is newer than this one's.
    private func project(from old: ClientSceneState) {
        pageNotes.sceneChanged(from: old, to: stored)
        if collapsedGroupIDs != stored.collapsedGroupIDs { collapsedGroupIDs = stored.collapsedGroupIDs }
        if collapsedProjectIDs != stored.collapsedProjectIDs { collapsedProjectIDs = stored.collapsedProjectIDs }
        if collapsedParentIDs != stored.collapsedParentIDs { collapsedParentIDs = stored.collapsedParentIDs }
        if shownHost != stored.selectedHost { shownHost = stored.selectedHost }
        let space = stored.shownSpaces[(stored.selectedHost ?? .local).rawValue]
        if storedSpace != space {
            storedSpace = space
            // Its header is only out of sight (`SpacePager`): the popover would stay without it.
            editingProject = nil
        }
        if simulatorShowsFrame != stored.simulatorShowsFrame { simulatorShowsFrame = stored.simulatorShowsFrame }
        if sidebarCollapsed != stored.sidebarCollapsed { sidebarCollapsed = stored.sidebarCollapsed }
        let width = SidebarWidth.shown(stored.sidebarWidth)
        if sidebarWidth != width { sidebarWidth = width }
        if canGoBack != stored.canGoBack { canGoBack = stored.canGoBack }
        if canGoForward != stored.canGoForward { canGoForward = stored.canGoForward }
        Self.update(tabSelections, from: old.selections, to: stored.selections)
        Self.update(focuses, from: old.focus, to: stored.focus)
        Self.update(drafts, from: old.drafts, to: stored.drafts)
        Self.update(attachments, from: old.draftAttachments, to: stored.draftAttachments)
        Self.update(files, from: old.files, to: stored.files)
        if shownProject != stored.selectedProject {
            if let previous = shownProject { selectedProjectFlags.set(previous, false) }
            shownProject = stored.selectedProject
            if let new = stored.selectedProject { selectedProjectFlags.set(new, true) }
        }
        guard shownSession != stored.selectedSession else { return }
        if let previous = shownSession { selectedFlags.set(previous, false) }
        shownSession = stored.selectedSession
        if let new = stored.selectedSession { selectedFlags.set(new, true) }
    }

    private static func update<Value: Equatable>(
        _ cells: ObservedCells<String, Value?>, from old: [String: Value], to new: [String: Value]
    ) {
        guard old != new else { return }
        for (key, value) in new where old[key] != value { cells.set(key, value) }
        for key in old.keys where new[key] == nil { cells.set(key, nil) }
    }

    /// Whether `session` is this window's selection. Reads its own flag only (not `state`), so a row reading it is
    /// woken by its own selection changing, never by another row's or by other window state.
    func isSelected(_ session: SessionID) -> Bool {
        selectedFlags[session]
    }

    /// `session`'s tab selection per region, resolved against its layout (`ClientSceneState.selection(in:)`); reads
    /// that session's cell only.
    func selection(in session: Session) -> SurfaceSelection {
        selection(in: session.id, layout: session.effectiveLayout)
    }

    /// `selection(in:)` from the session's id and layout (the workspace holds no `Session`, #634).
    func selection(in session: SessionID, layout: SessionLayout) -> SurfaceSelection {
        (tabSelections[session.description] ?? SurfaceSelection()).resolved(in: layout)
    }

    /// The agent's unsent composer text (`ClientSceneState.draft(for:)`); reads that agent's cell only.
    func draft(for agent: AgentID) -> String { drafts[agent.description] ?? "" }

    /// The agent's unsent composer attachments (`ClientSceneState.draftAttachments(for:)`); that agent's cell only.
    func draftAttachments(for agent: AgentID) -> ComposerAttachments {
        attachments[agent.description] ?? ComposerAttachments()
    }

    /// `session`'s Files tab state (`ClientSceneState.filesState(for:)`); reads that session's cell only.
    func filesState(for session: SessionID) -> FilesViewState { files[session.description] ?? FilesViewState() }

    func setFilesState(_ value: FilesViewState, for session: SessionID) {
        state.setFilesState(value, for: session)
    }
    var errorMessage: String?
    /// The pending restart's popover (#1248), hanging from its notice; closes with it (`WindowNotices`).
    var showsDaemonRestartPopover = false
    /// The text-preview editors this window shows, by tab, held by `PreviewTab` while it holds one: Go to Line (#1171)
    /// acts on the focused tab's.
    private(set) var editors: [PreviewTabID: EditorDocument] = [:]
    /// Where each preview tab's editor was while the tab is off screen (#1222): `PreviewTab` stores it on release and
    /// restores it on acquire.
    let editorPlaces = EditorPlaceMemory()

    /// An agent's range (#1174) for a text tab whose editor isn't up: handed over in `setEditor`, dropped with the host.
    @ObservationIgnored private var pendingEditorReveals: [PreviewTabID: EditorLineRange] = [:]

    func setEditor(_ document: EditorDocument, for tab: PreviewTabID) {
        editors[tab] = document
        if let range = pendingEditorReveals.removeValue(forKey: tab) { document.reveal(range) }
    }

    /// `document` left its tab (a newer one for the tab stays).
    func removeEditor(_ document: EditorDocument, for tab: PreviewTabID) {
        if editors[tab] === document { editors[tab] = nil }
    }

    /// A tab close that asks first (`TabCloseConfirmation`): a working agent's.
    var closeConfirmation: TabCloseConfirmation?
    /// A way into New Session was taken (#866): the window opens its palette on the draft (`RootView`), then clears it.
    private(set) var newSessionRequest: NewSessionRequest?
    /// New Session's drafts, one per host this window showed (#866): kept while the window lives, so ⌘N reopens one;
    /// emptied by a create, dropped with their project.
    @ObservationIgnored var newSessionDrafts: [HostRef: NewSessionDraft] = [:]
    /// Refused ones another draft took the place of.
    @ObservationIgnored let refusedDrafts = RefusedDrafts()
    /// New Session's on issues (#1617), apart from ⌘N's, and the title lookup one waits for.
    @ObservationIgnored let workItemDrafts = WorkItemDrafts()
    @ObservationIgnored var workItemStarter = WorkItemStarter()
    /// New Agent's, one per session (#1454).
    @ObservationIgnored let newAgentDrafts = NewAgentDrafts()
    /// "Rename…" on an agent's tab (#1454): the window opens its palette on that page (`RootView`), then clears it.
    var agentRenameRequest: AgentID?

    /// Opens New Session: on `project` when one is named (else the one the window shows; a draft with text or files
    /// keeps its own), with `prompt` in its composer (the unavailable-provider banner's last prompt, #235; "" keeps what it holds).
    func requestNewSession(in project: ProjectID? = nil, prompt: String = "") {
        newSessionRequest = NewSessionRequest(project: project, prompt: prompt)
    }

    /// New Session on an issue's page or link (#1617), its title looked up; `tabProject`: the browser tab's session's.
    func requestNewSession(on item: WorkItem, title: String?, tabProject: ProjectID?) {
        newSessionRequest = NewSessionRequest(project: tabProject, prompt: "", issue: .init(item: item, title: title))
    }

    /// The request was taken (the palette opened, or nothing could).
    func takeNewSessionRequest() -> NewSessionRequest? {
        defer { newSessionRequest = nil }
        return newSessionRequest
    }

    /// "Rename…" was picked (the sidebar's menu, the Session menu): the window opens its palette on the Rename Session step
    /// (`RootView`), then clears it (#867).
    private(set) var renameRequest: SessionID?

    func requestRename(_ session: SessionID) { renameRequest = session }

    /// Fork from Here was chosen on a reply (#147): the window opens its palette on the Fork Session step at that reply
    /// (`RootView`), then clears it (#917).
    private(set) var forkRequest: ForkRequest?

    func requestFork(_ request: ForkRequest) { forkRequest = request }

    func takeForkRequest() -> ForkRequest? {
        defer { forkRequest = nil }
        return forkRequest
    }

    func takeRenameRequest() -> SessionID? {
        defer { renameRequest = nil }
        return renameRequest
    }

    /// "Add Project…" was picked (the sidebar's `+`, a group header's menu): the window opens its palette on the Add
    /// Project step (`RootView`), then clears it (#916). `group`: the group the added
    /// project joins; `clone`: the address Clone is filled in with.
    private(set) var addProjectRequest: AddProjectRequest?

    func requestAddProject(group: GroupID? = nil, clone: String? = nil) { addProjectRequest = AddProjectRequest(group: group, clone: clone) }

    func takeAddProjectRequest() -> AddProjectRequest? {
        defer { addProjectRequest = nil }
        return addProjectRequest
    }

    /// An Archive the daemon refused `workRunning` (#836: an agent works, a background task or a terminal's job runs):
    /// asks before stopping it. The archive questions' types: `SceneModel+Archive.swift`.
    var confirmingArchive: ArchiveAsk?
    /// A parent's Archive refused `hasChildren`/`childrenWouldLoseWork` (#1269); the first one's title outlives its dismissal.
    /// The session being archived has work in the merge queue (`sessionQueued`, #1592).
    var queuedArchive: QueuedArchive?
    /// The merge queue output this window shows as a sheet.
    var mergeQueueLog: MergeQueueLogRequest?
    var childArchive: ChildArchive? { didSet { if let prompt = childArchive?.prompt, prompt.kind == .unfinishedChildren { unfinishedChildrenTitle = prompt.title } } }
    private(set) var unfinishedChildrenTitle = ""
    /// Detaching a child session from its parent, awaiting the person's answer (#704): from the row menu or a drag out of
    /// the parent's run. Presented by `RootView`.
    var confirmingDetach: DetachConfirmation?
    /// Sessions with an archive request in flight (`WorkspaceActions.archive`): a second click sends nothing. The sidebar
    /// keeps their rows (`SidebarModel(keeping:)`) whatever the mirror says, so a row leaves (and fades) only when the
    /// archive drops the id, never in the frame the window switches away from it.
    var archiving: Set<SessionID> = []
    /// A provider that went unavailable with something on it (#235), taken from `AppModel.providerLosses` by this window.
    var providerLoss: ProviderLoss?
    /// The archive the daemon refused because the worktree has uncommitted changes or its branch unmerged commits
    /// (`refusal`): asks before forcing it.
    var dirtyArchive: PendingArchive? {
        didSet { if let dirtyArchive { archiveRefusalTitle = dirtyArchive.refusal.title } }
    }
    /// The last refusal's title: the alert still shows it while it dismisses, when `dirtyArchive` is already nil.
    private(set) var archiveRefusalTitle = ""

    /// A started agent's account was chosen: asks first, since switching ends the conversation (`SessionAccountMenu.confirmSwitch`).
    var confirmingAccountSwitch: AccountSwitch?

    struct AccountSwitch: Identifiable, Hashable {
        let sessionID: SessionID
        let agentID: AgentID
        /// The target pin (nil = System).
        let accountID: AccountID?
        let accountName: String
        var id: AgentID { agentID }
    }

    /// Remove Project… was chosen (the project header menu or Settings): asks first (`RemoveProjectConfirmation`); a
    /// `sessionBusy` answer asks again with fresh counts.
    var confirmingRemoveProject: RemoveProjectConfirmation?
    /// A removal that kept owned worktrees: the alert listing them.
    var removeProjectKept: RemoveProjectKept?

    /// The project whose editor is open at its header (Edit Project…, #1583).
    var editingProject: ProjectID?
    /// The New Space or Edit Space form that is open (#1580).
    var spaceForm: SpaceFormRequest?
    /// The space Remove Space… asks about.
    var removingSpace: SpaceID?
    /// A space to show once the mirror has it (`showSpace`).
    @ObservationIgnored var awaitedSpace: SpaceID?
    /// The space a swipe let go for (#1581), shown once the sidebar's slide is there. Any other switch meanwhile drops it.
    var landingSpace: SpaceID?
    /// The Add Host sheet is open in this window.
    var showsAddHost = false
    /// Restored-terminal notices the person dismissed (or that timed out), by the restore they answered: a later
    /// daemon restart restores the terminal again with a new `restoredAt`, so its notice shows again. Transient.
    private var dismissedRestoreNotices: [TerminalID: Date] = [:]

    /// Notes mode per browser tab and the agent last viewed (#1646, `SceneModel+PageNotes.swift`).
    @ObservationIgnored let pageNotes = PageNotesModels()
    @ObservationIgnored let pageFinds = BrowserFindModels()
    @ObservationIgnored private var tasksModels: [AgentID: TasksModel] = [:]
    /// The Diff tab's review per session in this window (#1152, transient: navigator, Wrap Lines, collapsed cards, Viewed
    /// marks, the file to scroll to). Open in Diff sets the scroll target before showing the tab.
    var diffReviews: [SessionID: DiffReviewState] = [:]
    /// A preview's Reveal in Files Tab (#476) for this window's open Files tab, by session: one-shot, the tab clears it.
    var filesReveals: [SessionID: String] = [:]
    /// The tabs closed in this window, for Reopen Closed Tab (#1535, transient).
    var closedTabs = ClosedTabs()
    /// Tabs closed whose session event hasn't arrived, by session: never closed twice, nor given the focus.
    @ObservationIgnored var closingTabs: [SessionID: Set<Surface>] = [:]
    /// Remote media tabs (#317) on screen in this window, counted per tab (a tab moved between regions appears in the
    /// new place before it leaves the old one).
    private var shownMediaTabs: [BrowserTabID: Int] = [:]
    /// Session-menu Open Location (host/media tab), per request: its `BrowserHostToolbar` focuses the address field.
    private(set) var browserAddressFocusRequests: [BrowserTabID: Int] = [:]
    /// Reload asked for a remote media tab (#317, toolbar/menu/Session menu): its view restarts an ended video session.
    private(set) var browserMediaRestartRequests: [BrowserTabID: Int] = [:]
    /// The person's own back/forward/reload (#1230), per request: the tab's toolbar discards an address field edit.
    private(set) var browserOwnNavigations: [BrowserTabID: Int] = [:]

    /// Asks a surface focused through SwiftUI (Diff, a panel) to take keyboard focus, per request (`RegionFocusView`, #1502).
    private(set) var surfaceFocusRequests: [Surface: Int] = [:]
    /// Moves this window's keyboard focus between regions (#1502): the shown workspace's, set by itself.
    @ObservationIgnored weak var regionFocus: (any RegionFocusing)?

    func requestSurfaceFocus(_ surface: Surface) { surfaceFocusRequests[surface, default: 0] += 1 }

    /// The palette up over this window (not one opened on a page), for `PaletteLandingOverlay`; set by `PaletteLauncher`.
    var palette: PaletteModel?

    // MARK: Tab drag (#265)

    /// The tab drag this window started, while it lasts (transient, never persisted).
    private(set) var tabDrag: TabDragState?
    /// The dragged tab alone (`tabDrag?.surface`), changed only when a drag begins or ends: views that dim the source
    /// tab read this, so pointer updates (`tabDrag`) never re-render them.
    private(set) var draggedTab: Surface?
    /// Whether the primary mouse button is down: the drag watchdog's seam (tests replace it).
    @ObservationIgnored var mouseIsDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// How often the drag watchdog ticks (tests set a long one and tick by hand with `tickTabDragWatch()`).
    @ObservationIgnored var tabDragWatchInterval: Duration = TabDragWatchdog.interval
    @ObservationIgnored private var tabDragWatch: Task<Void, Never>?
    @ObservationIgnored private var tabDragWatchdog = TabDragWatchdog()
    @ObservationIgnored private var dropLatch = TabDropLatch()

    /// A tab bar's tab started dragging. Another surface replaces the drag; the same one keeps its target and pointer.
    /// Ignored once the button is up: a late payload request (the drop's data transfer) must not start a drag again.
    /// A new drag resets the drop latch, so a quick re-drag of the tab just dropped is never refused.
    func beginTabDrag(_ surface: Surface, from region: LayoutRegion) {
        guard tabDrag?.surface != surface else { return }
        guard mouseIsDown() else { return }
        tabDrag = TabDragState(surface: surface, sourceRegion: region)
        draggedTab = surface
        dropLatch.reset()
        watchTabDrag()
    }

    /// The drag ended: dropped, cancelled (Esc, released outside any zone), or the watchdog saw the button up.
    func endTabDrag() {
        tabDragWatch?.cancel()
        tabDragWatch = nil
        guard tabDrag != nil else { return }
        tabDrag = nil
        draggedTab = nil
    }

    /// The pointer moved over the workspace (workspace coordinates; nil: it left): re-targets the drag.
    func moveTabDrag(to point: CGPoint?, in geometry: TabDropGeometry) {
        guard var drag = tabDrag else { return }
        drag.move(to: point, in: geometry)
        if drag != tabDrag { tabDrag = drag }
    }

    /// The pointer left the workspace (`TabDragState.leaveWorkspace`: a toggle's own target stays).
    func leaveWorkspaceTabDrag() {
        guard var drag = tabDrag else { return }
        drag.leaveWorkspace()
        if drag != tabDrag { tabDrag = drag }
    }

    /// A target outside the workspace's coordinates (a toolbar toggle) is hovered, or left (nil).
    func hoverTabDrag(_ target: TabDropTarget?) {
        guard var drag = tabDrag else { return }
        drag.hover(target)
        if drag != tabDrag { tabDrag = drag }
    }

    /// True for the first handler of a drop of `surface`; a second handler of the same drop (within
    /// `TabDropLatch.window`) gets false and does nothing.
    func claimTabDrop(_ surface: Surface) -> Bool { dropLatch.claim(surface) }

    /// The safety net: SwiftUI reports the drag's end, but if that is ever missed the drag ends once the button is up.
    private func watchTabDrag() {
        tabDragWatch?.cancel()
        tabDragWatchdog = TabDragWatchdog()
        let interval = tabDragWatchInterval
        tabDragWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled, tickTabDragWatch() else { return }
            }
        }
    }

    /// One watchdog tick: ends the drag once the button stayed up (`TabDragWatchdog`). False when no drag is left.
    @discardableResult
    func tickTabDragWatch() -> Bool {
        guard tabDrag != nil else { return false }
        guard tabDragWatchdog.tick(mouseDown: mouseIsDown()) else { return true }
        endTabDrag()
        return false
    }

    /// This window's composer drafts (#130): attachments, kept press and sends, per agent, outliving the composer view.
    /// Transient (what persists goes through `setDraft`/`setDraftAttachments`); dropped with the agent or a host switch.
    @ObservationIgnored private var composerDrafts: [AgentID: ComposerDraft] = [:]

    /// The window's draft for `agent`, made by `make` the first time.
    func composerDraft(for agent: AgentID, make: () -> ComposerDraft) -> ComposerDraft {
        if let draft = composerDrafts[agent] { return draft }
        let draft = make()
        composerDrafts[agent] = draft
        for stored in pendingStored.removeValue(forKey: agent) ?? [] { draft.attachStored(stored) }
        return draft
    }

    /// What `agent`'s message field holds in this window, its composer up or not.
    func composerText(for agent: AgentID) -> String { composerDrafts[agent]?.text ?? draft(for: agent) }

    /// This window's per-agent surface state (ADR 0016): what an agent's surface has in flight or shows again when it
    /// comes back. Memory only; dropped with the agent or a host switch, like the drafts.
    @ObservationIgnored private let surfaceStates = AgentSurfaceStates()

    /// The window's surface state for `agent`: the same object on every ask until the agent is gone.
    func surfaceState(for agent: AgentID) -> AgentSurfaceState { surfaceStates.state(for: agent) }

    /// Screenshots attached from a simulator tab (#290) for drafts this window hasn't made yet.
    @ObservationIgnored private var pendingStored: [AgentID: [StoredAttachment]] = [:]

    /// Adds a stored attachment to `agent`'s draft in this window; a draft not made yet takes it when it is made. The
    /// draft's refusal (strip full, numbers exhausted) comes back; a pending one can't refuse yet.
    @discardableResult
    func attachToComposer(_ stored: StoredAttachment, agent: AgentID) -> String? {
        if let draft = composerDrafts[agent] { return draft.attachStored(stored) }
        pendingStored[agent, default: []].append(stored)
        return nil
    }

    /// This window's Tasks tab state for `agent` (selection, cleared rows, polled output); transient, never persisted.
    func tasksModel(for agent: AgentID) -> TasksModel {
        if let model = tasksModels[agent] { return model }
        let model = TasksModel()
        tasksModels[agent] = model
        return model
    }

    func showsRestoreNotice(for terminal: TerminalInfo) -> Bool {
        guard let restoredAt = terminal.restoredAt else { return false }
        return dismissedRestoreNotices[terminal.id] != restoredAt
    }

    func dismissRestoreNotice(for terminal: TerminalInfo) {
        guard let restoredAt = terminal.restoredAt else { return }
        dismissedRestoreNotices[terminal.id] = restoredAt
    }
    /// An opened invitation link for the Add Host sheet to take (link mode, prefilled); the sheet clears it.
    var addHostInvitation: String?

    /// The simulator the build queue is asked to open on (`showInBuildQueue`); the footer clears it.
    var queueRequest: BuildQueueRequest?

    /// An opened `percolator://pair` URL: Add Host in link mode with it, once no other sheet is up (`sheet(pairing:)`).
    func showInvitation(_ text: String) {
        addHostInvitation = text
        showsAddHost = true
    }

    /// Takes `app`'s opened invitation when this window can show it: it is the active window, nothing else
    /// window-modal is up (an alert, a dialog, New Session, the folder panel: it stays pending until that goes), and
    /// Add Host isn't open in Settings (that sheet takes it). Returns whether it took one.
    @discardableResult
    func takeInvitation(from app: AppModel, active: Bool) -> Bool {
        guard active, !hasOtherPresentation, !app.detachedAddHostOpen, let text = app.takePendingInvitation() else {
            return false
        }
        showInvitation(text)
        return true
    }

    /// Shows the next provider loss (`take`, only called when it will be shown) while this window is active and shows
    /// nothing else modal.
    @discardableResult
    func takeProviderLoss(active: Bool, take: () -> ProviderLoss?) -> Bool {
        guard active, !hasOtherPresentation, let loss = take() else { return false }
        providerLoss = loss
        return true
    }

    var trustReview: TrustReview?

    /// The Reclaim sheet of a project's Disk section (#805); cleared with the host or when its project goes.
    var diskReclaim: DiskReclaimModel?

    /// The Cleanup Rules sheet of a project's settings (#1730); cleared with the host or when its project goes.
    var cleanupRules: CleanupRulesModel?

    /// A preview tab's Save a Copy sheet (#1175); cleared with the host or when its session goes.
    var saveCopy: SaveCopyRequest?

    /// The Compare sheet of a customized panel (#1430), from its tab's menu; cleared with the host.
    var panelCompare: PanelCompareModel?
    /// A panel tab's settings sheet (#1568), from its menu or its Configure button; cleared with the host or when its session goes.
    var panelSettings: PanelSettingsSheetModel?
    /// The panel Reset to Bundled asks about (#1430); cleared with the host.
    var confirmingPanelReset: String?

    struct SaveCopyRequest {
        let id = UUID()
        let session: SessionID
        let model: SaveCopyModel
    }

    // MARK: Person approval (#492)

    /// The pending person approval this window presents (`PersonApprovalPresentation`); set by the window's side effects.
    var personApprovalID: String?

    @ObservationIgnored private var personApprovalModels: [String: PersonApprovalSheetModel] = [:]

    /// The sheet model of `request`, kept while it is presented (its arming clock survives the body re-running);
    /// models of other requests are dropped.
    func personApprovalModel(
        for request: PersonApprovalRequest, make: () -> PersonApprovalSheetModel
    ) -> PersonApprovalSheetModel {
        if let model = personApprovalModels[request.id] { return model }
        let model = make()
        personApprovalModels = [request.id: model]
        return model
    }

    // MARK: Window-modal presentations

    /// What views hold themselves (an alert, a dialog, the folder panel), by key: `reportsPresentation`.
    private(set) var presentations: Set<String> = []

    func setPresenting(_ key: String, _ isPresented: Bool) {
        if isPresented { presentations.insert(key) } else { presentations.remove(key) }
    }

    /// The window's own sheet. A window presents one sheet at a time (alerts and dialogs too), so the pairing prompt,
    /// a trust review and Add Host share one presentation.
    enum Sheet: Equatable, Sendable {
        case pairing, trustReview, diskReclaim, cleanupRules, saveCopy, panelCompare, panelSettings, spaceForm, removeSpace, mergeQueueLog, addHost
    }

    /// The sheet this window shows: the pairing prompt first (`pairing`: this window has it), then a trust review,
    /// then Add Host; the others wait and show once it goes. The prompt never interrupts another sheet: a window
    /// showing one reports it can't present the prompt, so the window never gets it.
    func sheet(pairing: Bool) -> Sheet? {
        if pairing { return .pairing }
        if trustReview != nil { return .trustReview }
        if diskReclaim != nil { return .diskReclaim }
        if cleanupRules != nil { return .cleanupRules }
        if saveCopy != nil { return .saveCopy }
        if panelCompare != nil { return .panelCompare }
        if panelSettings != nil { return .panelSettings }
        if spaceForm != nil { return .spaceForm }
        if removingSpace != nil { return .removeSpace }
        if mergeQueueLog != nil { return .mergeQueueLog }
        if showsAddHost { return .addHost }
        return nil
    }

    /// Anything window-modal up besides the window's own sheet: an alert, a dialog, New Session, Fork, the folder panel,
    /// a person approval (#492: invitations, alerts and the pairing prompt wait for it).
    var hasOtherPresentation: Bool {
        !presentations.isEmpty || errorMessage != nil || closeConfirmation != nil || confirmingArchive != nil || confirmingDetach != nil || dirtyArchive != nil
            || childArchive != nil || confirmingAccountSwitch != nil || confirmingRemoveProject != nil || removeProjectKept != nil
            || providerLoss != nil || personApprovalID != nil || diskReclaim != nil || saveCopy != nil || panelCompare != nil
            || panelSettings != nil || confirmingPanelReset != nil || spaceForm != nil || removingSpace != nil
            || queuedArchive != nil || mergeQueueLog != nil || cleanupRules != nil
    }

    /// Whether `project`'s page is this window's selection (#892). Reads its own flag only, as `isSelected(_:)`.
    func isSelected(project: ProjectID) -> Bool {
        selectedProjectFlags[project]
    }

    /// Whether this window can present the pairing prompt (`showingPairing`: it has it now): it shows it already, or
    /// nothing at all is up. Something that comes up over the prompt never takes it away.
    func canPresentPairing(showingPairing: Bool) -> Bool {
        switch sheet(pairing: showingPairing) {
        case .pairing: true
        case nil: !hasOtherPresentation
        case .trustReview, .diskReclaim, .cleanupRules, .saveCopy, .panelCompare, .panelSettings, .spaceForm, .removeSpace, .mergeQueueLog, .addHost: false
        }
    }

    var selectedSessionID: SessionID? {
        get { shownSession }
        set {
            // Every switch to another session is timed (#626); the transcript it shows ends it.
            if newValue != nil, newValue != shownSession { SessionSwitchProbe.shared.begin() }
            state.selectedSession = newValue
        }
    }

    /// The project whose page this window shows (#892); setting one clears the selected session (and back).
    var selectedProjectID: ProjectID? {
        get { shownProject }
        set { state.selectedProject = newValue }
    }

    /// The sidebar List's selection: a session row or a project header (#892).
    var selection: SceneSelection? {
        // `shownSession`/`shownProject` mirror `state` (#632), so this reads what `state.selection` would.
        get { shownSession.map(SceneSelection.session) ?? shownProject.map(SceneSelection.project) }
        set {
            // Every switch to another session is timed (#626), as `selectedSessionID` does.
            if case .session(let id)? = newValue, id != shownSession { SessionSwitchProbe.shared.begin() }
            state.selection = newValue
        }
    }

    /// The Overview / Settings choice of each project page in this window (#892); not restored (a page opens on Overview).
    /// Only for a project without a workspace (`ProjectPage`).
    var projectPageTabs: [ProjectID: ProjectPageTab] = [:]

    /// Shows `project`'s page on `tab`. `WorkspaceActions.showProjectSettings`/`showProjectOverview` are the ways in: they show
    /// the workspace's tab where there is one.
    func showProjectPage(_ project: ProjectID, tab: ProjectPageTab = .overview) {
        projectPageTabs[project] = tab
        selectedProjectID = project
    }

    /// The sessions ⌘1–9 reach, in the order the sidebar shows them (collapsed groups' projects left out). Kept here, set only
    /// when it changes, so the Session menu follows this alone and not every session update.
    private(set) var quickSwitch: [SidebarModel.QuickSwitchItem] = []

    /// Every session the sidebar lists, in its order: what ⇧⌘[ / ⇧⌘] walk. `quickSwitch` is its first nine.
    private(set) var cycleOrder: [SessionID] = []

    func setSessionOrder(_ items: [SidebarModel.QuickSwitchItem]) {
        let first = Array(items.prefix(9))
        if first != quickSwitch { quickSwitch = first }
        let order = items.map(\.id)
        if order != cycleOrder { cycleOrder = order }
    }

    /// Restores the stored state, drops a host that is no longer known (back to This Mac, nothing selected), then
    /// reconciles the selection against the selected host's sessions only: `sessions` answers nil for a host whose
    /// sessions aren't known yet (not connected), which leaves the selection for the connect-time reconcile.
    func restore(from stored: String, knownHosts: Set<HostRef>, sessions: (HostRef) -> [Session]?) {
        if let restored = ClientSceneState(encoded: stored) { state = restored }
        reconcile(withHosts: knownHosts)
        if let known = sessions(selectedHost) { reconcile(with: known) }
    }

    // MARK: Host

    /// The host this window shows: This Mac unless it selected a remote.
    var selectedHost: HostRef { shownHost ?? .local }

    /// Shows `ref`'s projects and sessions; another host than the current one clears the selected session.
    func selectHost(_ ref: HostRef) {
        // A host picker that selects right after `addHost` sees This Mac for one main-actor turn: scopes update after
        // hosts change, and the fix must not move side effects into `scope(for:)`.
        let before = selectedHost
        state.selectHost(ref)
        if selectedHost != before { clearHostState() }
    }

    /// Drops the transient state that names the previous host's ids (Diff selections, its trust review, New Session and tint
    /// projects, the fork sheet, close, archive, account-switch and remove-project confirmations, the
    /// kept-worktrees alert): never leave it up over another host.
    private func clearHostState() {
        queueRequest = nil
        tasksModels.removeAll()
        pageNotes.removeAll()
        pageFinds.removeAll()
        pendingEditorReveals.removeAll()
        projectPageTabs.removeAll()
        composerDrafts.removeAll()
        surfaceStates.removeAll()
        pendingStored.removeAll()
        diffReviews.removeAll()
        filesReveals.removeAll()
        closedTabs = ClosedTabs()
        closingTabs.removeAll()
        confirmingRemoveProject = nil
        removeProjectKept = nil
        confirmingArchive = nil
        childArchive = nil
        queuedArchive = nil
        mergeQueueLog = nil
        confirmingDetach = nil
        confirmingAccountSwitch = nil
        dirtyArchive = nil
        trustReview = nil
        diskReclaim = nil
        cleanupRules = nil
        saveCopy = nil
        panelCompare = nil
        panelSettings = nil
        confirmingPanelReset = nil
        spaceForm = nil
        removingSpace = nil
        awaitedSpace = nil
        landingSpace = nil
        personApprovalID = nil
        newSessionRequest = nil
        workItemStarter.cancel()
        renameRequest = nil
        agentRenameRequest = nil
        addProjectRequest = nil
        forkRequest = nil
        editingProject = nil
        closeConfirmation = nil
        endTabDrag()
    }

    /// `showSimulatorTab`'s wait.
    @ObservationIgnored var simulatorWait: Task<Void, Never>?

    /// Shows a session a notification or a session link asked for: its host first (another host clears the
    /// session and the host's transient state), then the session. The scope of a host selected this way exists already
    /// (`AppModel.takePendingSelection` drops unknown hosts); the connect-time reconcile then checks the session
    /// against that host's sessions. A live session's collapsed group expands through the selection's side effect
    /// (`RootView`'s `selectionAnchor`); an archived one is in no sidebar list (opened from Home): nothing to reveal.
    func show(_ target: HostSession) {
        selectHost(target.host)
        selectedSessionID = target.session
    }

    /// Shows a project Add Project added or pointed at: its page (#892), its collapsed group expanded. `layout` and
    /// `projects` are the shown host's; a project not grouped yet (its move lands later) expands through `RootView`'s
    /// project anchor when it is.
    func show(project: Project, layout: SidebarLayout, projects: [Project]) {
        selectedProjectID = project.id
        expandGroup(containing: project.id, in: layout, projects: projects)
    }

    /// What a window reports to `AppModel.setViewing`: the shown host's selected session while the window is active,
    /// nil when it isn't, shows none, or shows the host's state instead of its sessions (`hostUnavailable`).
    static func viewed(active: Bool, host: HostRef, selected: SessionID?, hostState: HostStateModel) -> HostSession? {
        guard active, !hostState.replacesContent, let selected else { return nil }
        return HostSession(host: host, session: selected)
    }

    /// A selected host that is no longer known (removed) falls back to This Mac with nothing selected.
    func reconcile(withHosts hosts: Set<HostRef>) {
        let before = selectedHost
        // A removed host's New Session draft goes with it (it holds that host's store).
        dropNewSessionDrafts(keeping: { hosts.contains($0.key) })
        newAgentDrafts.prune(hosts: hosts)
        workItemDrafts.prune(hosts: hosts)
        state = state.reconciled(withHosts: hosts)
        if selectedHost != before { clearHostState() }
    }

    /// Expands the sidebar group of `session`'s project when it is collapsed (no-op, and no state change, otherwise).
    /// `layout` is the shown host's `DaemonStore.sidebar`.
    func expandGroup(containing session: Session, in layout: SidebarLayout, projects: [Project]) {
        // The sidebar animates the change (`SidebarAnimationKey`).
        state.expandGroup(containing: session, in: layout, projects: projects)
    }

    /// Expands the sidebar group of `project` when it is collapsed (a project page shown, #892).
    func expandGroup(containing project: ProjectID, in layout: SidebarLayout, projects: [Project]) {
        state.expandGroup(containing: project, in: layout, projects: projects)
    }

    /// Drops the shown host's collapse keys of groups no longer in `groups` (the shown host's layout, while connected).
    func reconcile(withGroups groups: [GroupID]) {
        state = state.reconciled(withGroups: groups)
    }

    /// `id` was archived (#367): when it was the selected session the window lands on the previous live session it
    /// visited, else on `project`'s page (`ClientSceneState.landAfterArchiving`); it leaves the history either way.
    /// `isLive` says which visited entries still exist and are not archived.
    /// `agents` are the archived session's: their start errors go with it.
    func didArchive(_ id: SessionID, project: ProjectID, agents: [AgentID] = [], isLive: (SceneSelection) -> Bool) {
        var next = state
        let wasShown = next.selectedSession == id
        next.landAfterArchiving(id, project: project, isLive: isLive)
        if wasShown, case .session? = next.selection { SessionSwitchProbe.shared.begin() }
        state = next
        for agent in agents { clearStartError(agent) }
    }

    /// Back / Forward (#367): the previous or next visited selection `isLive` accepts. No-op when there is none.
    func goBack(isLive: (SceneSelection) -> Bool) { navigate { $0.goBack(isLive: isLive) } }
    func goForward(isLive: (SceneSelection) -> Bool) { navigate { $0.goForward(isLive: isLive) } }

    private func navigate(_ move: (inout ClientSceneState) -> Bool) {
        var next = state
        guard move(&next) else { return }
        if case .session(let id)? = next.selection, id != shownSession { SessionSwitchProbe.shared.begin() }
        state = next
    }

    /// ⇧⌘[ / ⇧⌘]: the session `step` places from the shown one in the sidebar's order (`cycleOrder`), wrapping.
    func cycleSession(_ step: Int) {
        guard let next = ClientSceneState.cycledSession(from: shownSession, in: cycleOrder, step: step) else { return }
        selectedSessionID = next
    }

    /// Whether ⇧⌘[ / ⇧⌘] have a session to show.
    var canCycleSessions: Bool {
        ClientSceneState.cycledSession(from: shownSession, in: cycleOrder, step: 1) != nil
    }

    /// Keeps the agent's unsent composer text; restored with the window and when the agent's tab comes back.
    func setDraft(_ text: String, for agent: AgentID) {
        guard draft(for: agent) != text else { return }
        state.setDraft(text, for: agent)
    }

    /// Keeps the agent's composer attachments (#130) beside its draft text; only ready ones are written out.
    func setDraftAttachments(_ value: ComposerAttachments, for agent: AgentID) {
        guard draftAttachments(for: agent) != value else { return }
        state.setDraftAttachments(value, for: agent)
    }

    /// The simulator tabs' "Show device frame" toggle (#351): per window, restored with it (`ClientSceneState`).
    func setSimulatorShowsFrame(_ shows: Bool) {
        guard simulatorShowsFrame != shows else { return }
        state.simulatorShowsFrame = shows
    }

    /// Puts `text` in the agent's composer draft (the composer takes it when its tab appears): a first prompt that
    /// couldn't start goes back where the person can send it again. A draft this window already made takes it too: the
    /// composer starts from the draft's text (#395).
    func seedDraft(_ text: String, for agent: AgentID) {
        setDraft(text, for: agent)
        composerDrafts[agent]?.setText(text)
    }

    /// Why an agent's first prompt (sent by New Session) couldn't start, shown above its composer until the next send.
    /// Transient: never restored.
    var startErrors: [AgentID: String] = [:]

    func clearStartError(_ agent: AgentID) {
        guard startErrors[agent] != nil else { return }
        startErrors[agent] = nil
    }

    /// The agent's New Session start error, shown above its composer until the next send (`clearStartError`).
    func startError(for agent: AgentID) -> String? { startErrors[agent] }

    /// Drops the start errors of agents no live (unarchived) session in `sessions` has; nothing else changes.
    func pruneStartErrors(keeping sessions: [Session]) {
        guard !startErrors.isEmpty else { return }
        let live = Set(sessions.filter { $0.status != .archived }.flatMap { $0.agents.map(\.id) })
        let kept = startErrors.filter { live.contains($0.key) }
        if kept.count != startErrors.count { startErrors = kept }
    }

    /// Sessions opened when first listed, their create not yet answered.
    @ObservationIgnored var openedWhenListed: Set<SessionID> = []

    /// A selected project that is gone (removed) leaves nothing selected (#892).
    func reconcile(withProjects projects: [Project]) {
        state = state.reconciled(withProjects: projects)
        let ids = Set(projects.map(\.id))
        projectPageTabs = projectPageTabs.filter { ids.contains($0.key) }
    }

    func reconcile(with sessions: [Session]) {
        state = state.reconciled(with: sessions).reconciled(withParents: sessions.map(\.id))
        pruneStartErrors(keeping: sessions)
        pruneDiffReviews(keeping: sessions)
        newAgentDrafts.prune(on: selectedHost, keeping: sessions)
        var closed = closedTabs
        closed.prune(keeping: sessions)
        if closed != closedTabs { closedTabs = closed }
    }

    /// Drops the Diff reviews of sessions gone or archived. A live session's stays even while its Diff tab is closed:
    /// it holds Viewed marks, and Open in Diff sets its scroll target before the daemon has opened the tab.
    func pruneDiffReviews(keeping sessions: [Session]) {
        guard !diffReviews.isEmpty else { return }
        let live = Set(sessions.filter { $0.status != .archived }.map(\.id))
        let kept = diffReviews.filter { live.contains($0.key) }
        if kept.count != diffReviews.count { diffReviews = kept }
    }

    /// The host's projects changed (a removal here or elsewhere, an add): transient state naming a project or session
    /// that is gone is dropped, then the scene is reconciled with the sessions left (selection, tab selections, focus,
    /// drafts, start errors). The kept-worktrees alert of a removal this window asked for stays.
    func projectsChanged(_ projects: [Project], sessions: [Session]) {
        let projectIDs = Set(projects.map(\.id))
        let sessionIDs = Set(sessions.map(\.id))
        // Closed ones too: they come back with their drafts.
        let agentIDs = Set(sessions.flatMap(\.ownedAgents).map(\.id))
        if let request = newSessionRequest, let id = request.project, !projectIDs.contains(id) { newSessionRequest = nil }
        if let id = renameRequest, !sessionIDs.contains(id) { renameRequest = nil }
        dropNewSessionDrafts(keeping: { $0.key != selectedHost || projectIDs.contains($0.value.projectID) })
        workItemDrafts.prune(on: selectedHost, projects: projectIDs)
        if let id = editingProject, !projectIDs.contains(id) { editingProject = nil }
        if let review = trustReview, !projectIDs.contains(review.id) { trustReview = nil }
        if let reclaim = diskReclaim, !projectIDs.contains(reclaim.projectID) { diskReclaim = nil }
        if let rules = cleanupRules, !projectIDs.contains(rules.projectID) { cleanupRules = nil }
        if let request = saveCopy, !sessionIDs.contains(request.session) { saveCopy = nil }
        if let sheet = panelSettings, !sessionIDs.contains(sheet.key.session) { panelSettings = nil }
        if let pending = confirmingRemoveProject, !projectIDs.contains(pending.projectID) { confirmingRemoveProject = nil }
        if let pending = confirmingArchive, !sessionIDs.contains(pending.id) { confirmingArchive = nil }
        if let pending = queuedArchive, !sessionIDs.contains(pending.id) { queuedArchive = nil }
        if let log = mergeQueueLog, !projectIDs.contains(log.project) { mergeQueueLog = nil }
        if let pending = childArchive, !sessionIDs.contains(pending.id) { childArchive = nil }
        if let pending = confirmingDetach, !sessionIDs.contains(pending.child) { confirmingDetach = nil }
        if let pending = dirtyArchive, !sessionIDs.contains(pending.id) { dirtyArchive = nil }
        if let pending = confirmingAccountSwitch, !sessionIDs.contains(pending.sessionID) { confirmingAccountSwitch = nil }
        if let pending = closeConfirmation, !sessionIDs.contains(pending.sessionID) { closeConfirmation = nil }
        if let fork = forkRequest, !sessionIDs.contains(fork.sessionID) || !agentIDs.contains(fork.agentID) { forkRequest = nil }
        pageNotes.retain(sessions: sessions)
        pageFinds.retain(sessions: sessions)
        tasksModels = tasksModels.filter { agentIDs.contains($0.key) }
        composerDrafts = composerDrafts.filter { agentIDs.contains($0.key) }
        surfaceStates.retain(agents: agentIDs)
        pendingStored = pendingStored.filter { agentIDs.contains($0.key) }
        let terminalIDs = Set(sessions.flatMap(\.terminals).map(\.id))
        dismissedRestoreNotices = dismissedRestoreNotices.filter { terminalIDs.contains($0.key) }
        reconcile(withProjects: projects)
        reconcile(with: sessions)
    }

    func selectedSession(in store: DaemonStore) -> Session? {
        selectedSessionID.flatMap { store.session($0) }
    }

    /// The session whose tabs this window shows: the selected one, else the selected project's workspace (#1635).
    func sessionOnScreen(in store: DaemonStore) -> Session? { sessionIDOnScreen(in: store).flatMap { store.session($0) } }

    /// `sessionOnScreen`'s id, whether the session is known yet or not; following it follows no session.
    func sessionIDOnScreen(in store: DaemonStore) -> SessionID? {
        selectedSessionID ?? selectedProjectID.flatMap { store.project($0)?.workspaceSessionID }
    }

    /// Whether this window shows `session`'s tabs, as `sessionOnScreen` picks it.
    func shows(_ session: Session) -> Bool {
        selectedSessionID == session.id || (selectedProjectID == session.projectID && session.isProjectWorkspace)
    }

    /// Selects the next (`+1`) or previous (`-1`) tab in the main region, wrapping around.
    func cycleMainTab(_ step: Int, in session: Session) {
        let tabs = session.effectiveLayout.main
        guard !tabs.isEmpty else { return }
        let current = selection(in: session).main.flatMap { tabs.firstIndex(of: $0) } ?? 0
        select(tabs[(current + step + tabs.count) % tabs.count], in: session)
    }

    /// Selects a tab (click, ⌘-number, cycling) and records it as the focused surface: a tab the person just chose
    /// takes focus when it appears.
    func select(_ surface: Surface, in session: Session) {
        state.select(surface, in: session)
        state.setFocus(surface, in: session)
        // A tab already on screen, or one that takes no focus by itself (Files), would leave the keys in another region.
        if shows(session) { regionFocus?.followFocus() }
    }

    /// What `focusedSurface` remembers for `session`, unresolved: tells whether something claimed focus meanwhile.
    func rememberedFocus(in session: SessionID) -> Surface? { focuses[session.description] }

    /// A `layout.revealed` (#67) from `host`'s `store`: selects the tab when this window shows that host and session
    /// (`ClientSceneState.reveal`). Unlike `select`, never records focus; never switches host or session.
    /// A `layout.reveal` with a `selection` (#1174) also selects that range in the preview tab's editor (once it shows).
    func reveal(_ reveal: LayoutRevealParams, on host: HostRef, in store: DaemonStore) {
        guard state.reveal(reveal, on: host, session: store.session(reveal.sessionID)), let range = reveal.selection,
              case .preview(let tab) = reveal.surface else { return }
        if let editor = editors[tab] { return editor.reveal(range) }
        // An image or PDF never gets an editor: nothing to hold.
        let path = store.session(reveal.sessionID)?.previewTabs?.first { $0.id == tab }?.path
        if let path, FilePreviewPresentation.opensEditor(path: path) { pendingEditorReveals[tab] = range }
    }

    /// What a tab's page view runs when it takes keyboard focus: makes the tab this window's focused surface in the
    /// session `current` returns. Holds this scene weakly (the view holds the handler).
    func browserFocusHandler(_ tab: BrowserTabID, current: @escaping @MainActor () -> Session?) -> @MainActor () -> Void {
        { [weak self] in
            if let self, let session = current() { setFocus(.browser(tab), in: session) }
        }
    }

    /// One of `session`'s remote media tabs (#317) is shown in this window (it shows its own Reconnecting… over the last picture).
    func holdsShownBrowserPage(in session: Session?) -> Bool {
        (session?.browserTabs ?? []).contains { shownMediaTabs[$0.id, default: 0] > 0 }
    }

    func mediaTabAppeared(_ tab: BrowserTabID) { shownMediaTabs[tab, default: 0] += 1 }
    func mediaTabDisappeared(_ tab: BrowserTabID) {
        let count = shownMediaTabs[tab, default: 0] - 1
        shownMediaTabs[tab] = count > 0 ? count : nil
    }

    func requestAddressFocus(_ tab: BrowserTabID) { browserAddressFocusRequests[tab, default: 0] += 1 }
    func requestMediaRestart(_ tab: BrowserTabID) { browserMediaRestartRequests[tab, default: 0] += 1 }
    func findModel(for tab: BrowserTabID, store: DaemonStore) -> BrowserFindModel { pageFinds.model(for: tab, store: store) }
    func noteOwnNavigation(_ tab: BrowserTabID) { browserOwnNavigations[tab, default: 0] += 1 }
}
