import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// A scripted `ToolContext`: records calls, answers from `tabs`, fails with `failure` when set. `openBrowser` waits for
/// a `browserTabs` call first when `openWaitsForList` (to prove two requests are in flight at once).
actor FakeToolContext: ToolContext {
    static let host = HostID(rawValue: "mac")
    var tabs: [BrowserTab] = []
    var failure: (any Error)?
    var opened: [(url: String, path: String?, region: LayoutRegion?)] = []
    var listed = 0
    private let openWaitsForList: Bool
    private var listWaiters: [CheckedContinuation<Void, Never>] = []

    func fail(with error: (any Error)?) { failure = error }

    /// A `path` opens as `file:///ws/<path>` (the daemon resolves it; this stands in for the answer).
    func openBrowser(url: String, path: String?, region: LayoutRegion?) async throws -> BrowserTab {
        if openWaitsForList && listed == 0 {
            await withCheckedContinuation { listWaiters.append($0) }
        }
        if let failure { throw failure }
        opened.append((url, path, region))
        let tab = BrowserTab(id: BrowserTabID(host: Self.host, local: "t\(opened.count)"), url: path.map { "file:///ws/\($0)" } ?? url)
        tabs.append(tab)
        return tab
    }

    func browserTabs() async throws -> [BrowserTab] {
        listed += 1
        let waiters = listWaiters
        listWaiters = []
        waiters.forEach { $0.resume() }
        if let failure { throw failure }
        return tabs
    }

    // MARK: workspace (#67)

    /// One workspace call, as recorded.
    enum WorkspaceCall: Equatable {
        case apply([LayoutOp]), closeTab(Surface, [LayoutOp]), reveal(Surface), openTerminal(String?), closeTerminal(TerminalID)
        case revealSelection(Surface, EditorLineRange)
        case editorSelections
        case openPreview(String, LayoutRegion?)
        case rename(String)
        case report(SessionOutcomeState, String, confirm: Bool = false)
        case spawn(prompt: String, base: String?, projectRoot: Bool?, provider: String?, model: String?, effort: String?, completion: String? = nil, project: ProjectID? = nil)
        case plan(summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem])
        case list
        case send(to: String?, agent: String? = nil, text: String)
        case addAgent(prompt: String, name: String? = nil, provider: String? = nil, model: String? = nil, effort: String? = nil, completion: String? = nil)
        case closeAgent(String, stopWork: Bool)
        case stop(String)
        case archive(String)
        case submitToQueue(verify: String?, verified: Bool, outcome: SessionOutcomeState, summary: String), queueStatus, leaveQueue
        case compact(focus: String?, minTokens: Int?, next: String?)
        case panels, openPanel(String, [String: JSONValue]?, LayoutRegion?), panelView(PanelTabID)
        case checkPanel(String, props: [String: JSONValue]?, state: [String: JSONValue]?, event: JSONValue?, screenshot: PanelPictureRequest? = nil)
    }

    static let sessionID = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a1")
    /// The session the workspace tools see: one agent (`agent`) in main, its layout as `LayoutEngine` changes it.
    var current = Session(
        id: sessionID, projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root, status: .idle,
        agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    var workspaceCalls: [WorkspaceCall] = []
    /// Thrown by the next `reveal` (after it is recorded).
    private var revealFailure: (any Error)?
    /// Thrown by the next `applyLayout` (after it is recorded).
    private var applyFailure: (any Error)?
    /// Thrown by the next `openPreview` (after it is recorded).
    private var previewFailure: (any Error)?
    nonisolated let agentID: AgentID?

    init(tabs: [BrowserTab] = [], openWaitsForList: Bool = false, agentID: AgentID? = FakeToolContext.agent) {
        self.tabs = tabs
        self.openWaitsForList = openWaitsForList
        self.agentID = agentID
    }

    func failReveal(with error: any Error) { revealFailure = error }
    func failNextApply(with error: any Error) { applyFailure = error }
    func failNextPreview(with error: any Error) { previewFailure = error }
    /// Thrown by the next `closeTab` (after it is recorded).
    private var closeFailure: (any Error)?
    func failNextClose(with error: any Error) { closeFailure = error }

    /// Places `surfaces` in `region` (adding terminals/browser/simulator tabs to the session as needed).
    func place(_ surfaces: [Surface], in region: LayoutRegion, collapsed: Bool? = nil) throws {
        for surface in surfaces {
            switch surface {
            case .terminal(let id):
                current.terminals.append(TerminalInfo(id: id, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0)))
            case .browser(let id):
                current.browserTabs = (current.browserTabs ?? []) + [BrowserTab(id: id, url: "https://a.test/")]
            case .simulator(let id):
                current.simulatorTabs = (current.simulatorTabs ?? []) + [SimulatorTab(id: id, udid: "UDID-1")]
            default: break
            }
            current.layout = try LayoutEngine.apply(.openTab(surface, in: region, at: nil), to: current.effectiveLayout, in: current)
        }
        if let collapsed { current.layout = try LayoutEngine.apply(.setCollapsed(region, collapsed), to: current.effectiveLayout, in: current) }
    }

    func setSession(_ session: Session) { current = session }

    /// Fails `session()` alone (every other call still answers).
    private var sessionFailure: (any Error)?
    func failSessionReads(with error: any Error) { sessionFailure = error }

    func session() async throws -> Session {
        if let failure { throw failure }
        if let sessionFailure { throw sessionFailure }
        return current
    }

    func applyLayout(_ ops: [LayoutOp]) async throws -> Session {
        workspaceCalls.append(.apply(ops))
        if let once = applyFailure {
            applyFailure = nil
            throw once
        }
        if let failure { throw failure }
        var layout = current.effectiveLayout
        for op in ops { layout = try LayoutEngine.apply(op, to: layout, in: current) }
        current.layout = layout
        return current
    }

    func closeTab(_ surface: Surface, ops: [LayoutOp]) async throws {
        workspaceCalls.append(.closeTab(surface, ops))
        if let once = closeFailure {
            closeFailure = nil
            throw once
        }
        if let failure { throw failure }
        var layout = current.effectiveLayout
        for op in ops { layout = try LayoutEngine.apply(op, to: layout, in: current) }
        current.layout = layout
        if case .browser(let id) = surface { tabs.removeAll { $0.id == id } }
        // The daemon drops a closed simulator tab's record.
        if case .simulator(let id) = surface { current.simulatorTabs?.removeAll { $0.id == id } }
    }

    func reveal(_ surface: Surface) async throws {
        workspaceCalls.append(.reveal(surface))
        if let once = revealFailure {
            revealFailure = nil
            throw once
        }
        if let failure { throw failure }
    }

    /// `editor_selection`'s answer (#1174).
    var selectionsAnswer = EditorSelections(selections: [])

    func setSelections(_ selections: EditorSelections) { selectionsAnswer = selections }

    func reveal(_ surface: Surface, selection: EditorLineRange) async throws {
        workspaceCalls.append(.revealSelection(surface, selection))
        if let once = revealFailure {
            revealFailure = nil
            throw once
        }
        if let failure { throw failure }
    }

    func editorSelections() async throws -> EditorSelections {
        workspaceCalls.append(.editorSelections)
        if let failure { throw failure }
        return selectionsAnswer
    }

    func openTerminal(preset: String?) async throws -> TerminalInfo {
        workspaceCalls.append(.openTerminal(preset))
        if let failure { throw failure }
        let id = TerminalID(host: Self.host, local: "t\(current.terminals.count + 1)")
        try place([.terminal(id)], in: .bottom)
        return current.terminals.last ?? TerminalInfo(id: id, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
    }

    /// As the daemon (`PreviewTabs.open`): the tab already on `path` stays where it is, else a new one in `region` (side).
    func renameSession(title: String) async throws {
        workspaceCalls.append(.rename(title))
        if let failure { throw failure }
        current.name = title
    }

    /// What the daemon answers `session.report` (#1120: an unconfirmed `done` may come back refused with a message).
    var reportAnswer = SessionReportAnswer.stored

    func answerReports(with answer: SessionReportAnswer) { reportAnswer = answer }

    func reportSession(state: SessionOutcomeState, summary: String, confirm: Bool) async throws -> SessionReportAnswer {
        workspaceCalls.append(.report(state, summary, confirm: confirm))
        if let failure { throw failure }
        return reportAnswer
    }

    /// What the daemon answers `session.spawn` (#699).
    var spawnAnswer = SpawnedSession.created(id: "test:child-1", name: "Fix the flaky test")
    /// What the daemon answers `session.plan` (#1069).
    var planAnswer = SpawnPlan(id: "p", summary: "s", items: [SpawnPlanItem(id: "i", title: "t", purpose: "")], requestedAt: Date(timeIntervalSince1970: 0))

    func answerSpawns(with answer: SpawnedSession) { spawnAnswer = answer }
    func answerPlans(with plan: SpawnPlan) { planAnswer = plan }

    func planSessions(summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem]) async throws -> SpawnPlan {
        workspaceCalls.append(.plan(summary: summary, mode: mode, items: items))
        if let failure { throw failure }
        return planAnswer
    }

    func spawnSession(prompt: String, base: String?, projectRoot: Bool?, provider: String?, model: String?, effort: String?, completion: String?, project: ProjectID?) async throws -> SpawnedSession {
        workspaceCalls.append(.spawn(prompt: prompt, base: base, projectRoot: projectRoot, provider: provider, model: model, effort: effort, completion: completion, project: project))
        if let failure { throw failure }
        return spawnAnswer
    }

    /// What the daemon answers `session.list` and `session.send` (#701).
    var listAnswer: [SessionDigest] = []
    /// The projects `session.list` names (#1132); nil = an older daemon's answer.
    var projectsAnswer: [ProjectDigest]?
    var sendAnswer = SessionSent(status: .delivered)

    func setListAnswer(_ answer: [SessionDigest]) { listAnswer = answer }
    func setProjectsAnswer(_ answer: [ProjectDigest]?) { projectsAnswer = answer }
    func setSendAnswer(_ answer: SessionSent) { sendAnswer = answer }

    func listSessions() async throws -> SessionDigests {
        workspaceCalls.append(.list)
        if let failure { throw failure }
        return SessionDigests(sessions: listAnswer, projects: projectsAnswer)
    }

    func sendSession(to: String?, agent: String?, text: String) async throws -> SessionSent {
        workspaceCalls.append(.send(to: to, agent: agent, text: text))
        if let failure { throw failure }
        return sendAnswer
    }

    /// What the daemon answers `session.spawn` `asAgent` (#1454).
    var addAnswer = AddedAgent.created(id: "test:agent-2", name: "Review the diff")

    func answerAdds(with answer: AddedAgent) { addAnswer = answer }

    func addAgent(prompt: String, name: String?, provider: String?, model: String?, effort: String?, completion: String?) async throws -> AddedAgent {
        workspaceCalls.append(.addAgent(prompt: prompt, name: name, provider: provider, model: model, effort: effort, completion: completion))
        if let failure { throw failure }
        return addAnswer
    }

    func closeAgent(_ id: String, stopWork: Bool) async throws {
        workspaceCalls.append(.closeAgent(id, stopWork: stopWork))
        if let failure { throw failure }
    }

    /// What the daemon answers `session.archive` (#702).
    var archiveAnswer = ArchivedSession()

    func setArchiveAnswer(_ answer: ArchivedSession) { archiveAnswer = answer }

    func stopSession(_ id: String) async throws {
        workspaceCalls.append(.stop(id))
        if let failure { throw failure }
    }

    func archiveSession(_ id: String) async throws -> ArchivedSession {
        workspaceCalls.append(.archive(id))
        if let failure { throw failure }
        return archiveAnswer
    }

    /// What the daemon answers `agent.compact` (#905).
    var compactAnswer = AgentCompactResult(queued: true, contextTokens: 120_000)

    func setCompactAnswer(_ answer: AgentCompactResult) { compactAnswer = answer }

    func compactSession(focus: String?, minTokens: Int?, next: String?) async throws -> AgentCompactResult {
        workspaceCalls.append(.compact(focus: focus, minTokens: minTokens, next: next))
        if let failure { throw failure }
        return compactAnswer
    }

    // MARK: merge queue (#1591)

    private var ticket = MergeQueueTicket(landing: nil)
    func setTicket(_ ticket: MergeQueueTicket) { self.ticket = ticket }

    private func queue(_ call: WorkspaceCall) throws -> MergeQueueTicket {
        workspaceCalls.append(call)
        if let failure { throw failure }
        return ticket
    }

    func submitToMergeQueue(verify: String?, verified: Bool, outcome: SessionOutcomeState, summary: String) async throws -> MergeQueueTicket {
        try queue(.submitToQueue(verify: verify, verified: verified, outcome: outcome, summary: summary))
    }
    func mergeQueueStatus() async throws -> MergeQueueTicket { try queue(.queueStatus) }
    func removeFromMergeQueue() async throws -> MergeQueueTicket { try queue(.leaveQueue) }

    // MARK: history (#1150)

    var historySearchAnswer = HistorySearchResults(hits: [])
    var historyReadAnswer = HistoryReadPage(agentID: AgentID(host: host, local: "a"), sessionID: sessionID, conversationID: "c", current: true, total: 0, entries: [])
    var historySearches: [HistorySearchParams] = []
    var historyReads: [HistoryReadParams] = []

    func setHistory(search: HistorySearchResults? = nil, read: HistoryReadPage? = nil) {
        if let search { historySearchAnswer = search }
        if let read { historyReadAnswer = read }
    }

    func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults {
        historySearches.append(params)
        if let failure { throw failure }
        return historySearchAnswer
    }

    func readHistory(_ params: HistoryReadParams) async throws -> HistoryReadPage {
        historyReads.append(params)
        if let failure { throw failure }
        return historyReadAnswer
    }

    // MARK: disk (#810)

    var diskUsageAnswer = DiskUsage(projectID: ProjectID(host: host, local: "p"), scannedAt: Date(timeIntervalSince1970: 0), volumes: [], checkouts: [])
    var pruneAnswer = DiskReclaimResult(projectID: ProjectID(host: host, local: "p"), dryRun: false, entries: [], freedBytes: 0)
    var diskUsageCalls = 0
    /// `dryRun` of each prune.
    var pruneCalls: [Bool] = []

    func setDisk(usage: DiskUsage? = nil, prune: DiskReclaimResult? = nil) {
        if let usage { diskUsageAnswer = usage }
        if let prune { pruneAnswer = prune }
    }

    // MARK: project (#1382)

    var projectAnswer = Project(id: ProjectID(host: host, local: "p"), name: "snout", path: "/repo/snout", isGitRepository: true)
    /// Each `project.settings` call's changes and scope.
    var projectSettingsCalls: [(changes: [ProjectSettingKey: SettingChange], shared: Bool)] = []

    func setProject(_ project: Project) { projectAnswer = project }

    var skipped: DiskSkipped? = DiskSkipped(paths: [])
    var skippedCalls = 0
    /// `diskSkipped` never answers, until cancelled.
    var skippedHangs = false
    func setSkipped(_ answer: DiskSkipped?) { skipped = answer }
    func hangSkipped() { skippedHangs = true }
    func diskSkipped() async throws -> DiskSkipped {
        skippedCalls += 1
        if skippedHangs { try await Task.sleep(for: .seconds(600)) }
        guard let skipped else { throw ToolError("lost") }
        return skipped
    }
    func projectSettings(changes: [ProjectSettingKey: SettingChange], shared: Bool) async throws -> Project {
        projectSettingsCalls.append((changes, shared))
        if let failure { throw failure }
        return projectAnswer
    }

    var projectRequestAnswer = ProjectRequested(requestID: "r")
    func setProjectRequestAnswer(_ answer: ProjectRequested) { projectRequestAnswer = answer }
    /// Each `requestProject` call: kind, path, url, name, space, location, reason.
    private(set) var projectRequests: [[String?]] = []
    func requestProject(
        _ kind: ProjectRequest.Kind, path: String?, url: String?, name: String?, space: String?, location: String?, reason: String
    ) async throws -> ProjectRequested {
        projectRequests.append([kind.rawValue, path, url, name, space, location, reason])
        if let failure { throw failure }
        return projectRequestAnswer
    }

    var setupTestAnswer = ProjectSetupTest(passed: true)
    func setSetupTest(_ test: ProjectSetupTest) { setupTestAnswer = test }
    func testProjectSetup() async throws -> ProjectSetupTest {
        if let failure { throw failure }
        return setupTestAnswer
    }

    private(set) var recordedSetups: [[[String]?]] = []
    func recordProjectSetup(files: [String]?, toolFiles: [String]?) async throws {
        if let failure { throw failure }
        recordedSetups.append([files, toolFiles])
    }

    func diskUsage() async throws -> DiskUsage {
        diskUsageCalls += 1
        if let failure { throw failure }
        return diskUsageAnswer
    }

    func diskPrune(dryRun: Bool) async throws -> DiskReclaimResult {
        pruneCalls.append(dryRun)
        if let failure { throw failure }
        return pruneAnswer
    }

    func openPreview(path: String, region: LayoutRegion?) async throws -> PreviewTab {
        workspaceCalls.append(.openPreview(path, region))
        if let once = previewFailure {
            previewFailure = nil
            throw once
        }
        if let failure { throw failure }
        let newID = PreviewTabID(host: Self.host, local: "p\((current.previewTabs ?? []).count + 1)")
        let (session, tab) = try PreviewTabs.open(path: path, region: region, in: current, newID: newID)
        current = session
        return tab
    }

    // MARK: panels (#1426)

    var panelsAnswer: [PanelInfo] = []
    var checkAnswer = PanelCheckResult()
    var viewAnswer: PanelView?
    func setPanels(_ panels: [PanelInfo]) { panelsAnswer = panels }
    func setCheck(_ result: PanelCheckResult) { checkAnswer = result }
    func setView(_ view: PanelView) { viewAnswer = view }

    func panels() async throws -> [PanelInfo] {
        workspaceCalls.append(.panels)
        if let failure { throw failure }
        return panelsAnswer
    }

    /// A new tab of `name` in `region` (main by default), like the daemon's answer.
    func openPanel(name: String, props: [String: JSONValue]?, region: LayoutRegion?) async throws -> PanelTab {
        workspaceCalls.append(.openPanel(name, props, region))
        if let failure { throw failure }
        let tab = PanelTab(id: PanelTabID(host: Self.host, local: "pn\((current.panelTabs ?? []).count + 1)"), panel: name, props: props)
        current.panelTabs = (current.panelTabs ?? []) + [tab]
        var layout = current.effectiveLayout
        let placed = layout.openingRegion(for: .panel(tab.id), named: region)
        layout.setSurfaces(layout.surfaces(in: placed) + [.panel(tab.id)], in: placed)
        current.layout = layout
        return tab
    }

    func checkPanel(name: String, props: [String: JSONValue]?, state: [String: JSONValue]?, event: JSONValue?, screenshot: PanelPictureRequest?) async throws -> PanelCheckResult {
        workspaceCalls.append(.checkPanel(name, props: props, state: state, event: event, screenshot: screenshot))
        if let failure { throw failure }
        return checkAnswer
    }

    func panelView(_ tab: PanelTabID) async throws -> PanelView {
        workspaceCalls.append(.panelView(tab))
        if let failure { throw failure }
        return viewAnswer ?? PanelView(sessionID: Self.sessionID, tabID: tab)
    }

    func closeTerminal(_ id: TerminalID) async throws {
        workspaceCalls.append(.closeTerminal(id))
        if let failure { throw failure }
        current.terminals.removeAll { $0.id == id }
        for region in LayoutRegion.allCases {
            var layout = current.effectiveLayout
            layout.setSurfaces(layout.surfaces(in: region).filter { $0 != .terminal(id) }, in: region)
            current.layout = layout
        }
    }

    // MARK: browser pages (#318)

    struct CdpCall: Equatable, Sendable {
        var tab: BrowserTabID
        var method: String
        var params: JSONValue?
        var resend: Bool
        var reads = false
        var pointer: BrowserAgentPointer?
    }

    enum PageCall: Equatable, Sendable {
        case navigate(BrowserTabID, String), back(BrowserTabID), forward(BrowserTabID), reload(BrowserTabID)
    }

    var cdpCalls: [CdpCall] = []
    var pageCalls: [PageCall] = []
    /// nil: page-state reads (`browser_open`'s load wait, #1164) answer the tab's address loaded, anything else `{}`.
    private var cdpResponder: (@Sendable (CdpCall) throws -> BrowserCdpResult)?

    /// Awaited by every CDP call after it is recorded and before it is answered (a slow daemon: sleeps on a `ManualClock`).
    private var cdpDelay: (@Sendable (CdpCall) async throws -> Void)?
    func delayCDP(_ delay: @escaping @Sendable (CdpCall) async throws -> Void) { cdpDelay = delay }

    func respondToCDP(_ responder: @escaping @Sendable (CdpCall) throws -> BrowserCdpResult) { cdpResponder = responder }
    func setTabs(_ tabs: [BrowserTab]) { self.tabs = tabs }

    func browserCDP(
        tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, reads: Bool, pointer: BrowserAgentPointer?
    ) async throws -> BrowserCdpResult {
        let call = CdpCall(tab: tab, method: method, params: params, resend: resend, reads: reads, pointer: pointer)
        cdpCalls.append(call)
        if let failure { throw failure }
        if let cdpDelay { try await cdpDelay(call) }
        if let cdpResponder { return try cdpResponder(call) }
        guard call.params?["expression"]?.stringValue == BrowserPage.pageStateScript, let page = tabs.first(where: { $0.id == tab }) else {
            return BrowserCdpResult(result: .object([:]))
        }
        let state: JSONValue = .object(["fresh": .bool(true), "ready": .string("complete"), "url": .string(page.url), "title": .string("")])
        return BrowserCdpResult(result: .object(["result": .object(["type": .string("object"), "value": state])]))
    }

    /// Thrown once by the next navigate/back/forward (after it is recorded, or instead of failing every call).
    private var nextPageFailure: (any Error)?
    func failNextPageCall(_ error: any Error) { nextPageFailure = error }

    func navigateBrowser(tab: BrowserTabID, url: String) async throws {
        pageCalls.append(.navigate(tab, url))
        if let once = nextPageFailure {
            nextPageFailure = nil
            throw once
        }
        if let failure { throw failure }
    }

    func browserHistory(tab: BrowserTabID, step: BrowserHistoryStep) async throws {
        let call: PageCall = switch step {
        case .back: .back(tab)
        case .forward: .forward(tab)
        case .reload: .reload(tab)
        }
        pageCalls.append(call)
        if let failure { throw failure }
    }

    // MARK: simulators

    /// One simulator call, as recorded.
    enum SimulatorCall: Equatable {
        case list, open(String), close(String), screenshot(String), touch(String, [SimulatorTouch]), text(String, String, [String])
        case button(String, SimulatorButton), uiTree(String), control(String, SimulatorSetting, String)
        case app(String, SimulatorAppAction, String)
        case fold(String, Double)
        case rotate(String, SimulatorRotateDirection?, SimulatorOrientation?), recover(String), erase(String)
        case keep(String?, Int?)
        case services([String: Bool], [String], [String] = [])
        case ensure(String?)
    }

    var devices: [SimulatorDevice] = []
    var simulatorCalls: [SimulatorCall] = []
    var tree = SimulatorUITree(width: 402, height: 874, elements: [])
    var png = Data()
    /// Touch batches (0-based, counted over every touch call) that throw `touchFailure` after being recorded.
    var failingTouches: Set<Int> = []
    var touchFailure: any Error = ToolError("touch failed")
    private var touchCount = 0

    /// Thrown once by the next recorded call (after it is recorded).
    private var nextFailure: (any Error)?
    func failNextSimulatorCall(_ error: any Error) { nextFailure = error }
    func setDevices(_ devices: [SimulatorDevice]) { self.devices = devices }
    func setTree(_ tree: SimulatorUITree) { self.tree = tree }
    /// Answered by the next `simulatorUITree` calls in order, before `tree` (#1368: screens that change).
    var queuedTrees: [SimulatorUITree] = []
    func queueTrees(_ trees: [SimulatorUITree]) { queuedTrees = trees }
    func setPNG(_ png: Data) { self.png = png }
    func failTouches(_ indices: Set<Int>, with error: any Error) {
        failingTouches = indices
        touchFailure = error
    }
    /// Every call but `list` (what reached the "daemon" for a device).
    var deviceCalls: [SimulatorCall] { simulatorCalls.filter { $0 != .list } }

    private func record(_ call: SimulatorCall) throws {
        simulatorCalls.append(call)
        if let once = nextFailure {
            nextFailure = nil
            throw once
        }
        if let failure { throw failure }
    }

    /// Thrown by every `simulators()` call after it is recorded (nil = none).
    var listFailure: (any Error)?
    func failLists(_ error: any Error) { listFailure = error }

    func simulators() async throws -> [SimulatorDevice] {
        try record(.list)
        if let listFailure { throw listFailure }
        return devices
    }

    /// The `newTab` of each `openSimulator`, in order.
    var openNewTabs: [Bool] = []
    /// What the next `openSimulator` answers as `replaced` (the switch is `DaemonSession`'s; #1349).
    private var nextReplaced: SimulatorOpened.Replaced?
    func replaceNextOpen(_ udid: String, booted: Bool = true) { nextReplaced = SimulatorOpened.Replaced(udid: udid, booted: booted) }

    func openSimulator(udid: String, newTab: Bool) async throws -> SimulatorOpened {
        try record(.open(udid))
        openNewTabs.append(newTab)
        let replaced = nextReplaced
        nextReplaced = nil
        // As the daemon: the device is booted from now on.
        guard let index = devices.firstIndex(where: { $0.udid == udid }) else {
            let device = SimulatorDevice(udid: udid, name: "Device", runtime: "iOS 27.0", state: .booted, isAvailable: true)
            return SimulatorOpened(device: device, tab: SimulatorTabID(host: Self.host, local: "sim-\(udid)"), replaced: replaced)
        }
        devices[index].state = .booted
        return SimulatorOpened(device: devices[index], tab: SimulatorTabID(host: Self.host, local: "sim-\(udid)"), replaced: replaced)
    }

    func closeSimulator(udid: String) async throws { try record(.close(udid)) }

    var isolation = true
    func setIsolation(_ isolation: Bool) { self.isolation = isolation }

    var currentUDID: String?
    func currentSimulator() async -> String? { currentUDID }
    func setCurrentSimulator(_ udid: String?) async { currentUDID = udid }
    func simulatorIsolation() async throws -> Bool { isolation }

    /// What `ensureSimulator` creates (listed from then on).
    var ensuredDevice = SimulatorDevice(udid: "NEW-1", name: "ptr-x-iPhone", runtime: "iOS 27.0", state: .shutdown, isAvailable: true, ownedBySession: true)
    private var ensureFailure: (any Error)?
    func failNextEnsure(_ error: any Error) { ensureFailure = error }
    func ensureSimulator(type: String?) async throws -> SimulatorDevice {
        try record(.ensure(type))
        if let once = ensureFailure {
            ensureFailure = nil
            throw once
        }
        devices.append(ensuredDevice)
        return ensuredDevice
    }

    func simulatorScreenshot(udid: String) async throws -> Data {
        try record(.screenshot(udid))
        return png
    }

    func simulatorTouch(udid: String, events: [SimulatorTouch]) async throws {
        try record(.touch(udid, events))
        defer { touchCount += 1 }
        if failingTouches.contains(touchCount) { throw touchFailure }
    }

    func simulatorGesture(udid: String, batches: [[SimulatorTouch]], spacing: Duration, sleep: @escaping SimulatorSleeper) async throws {
        try await SimulatorGesture.perform(batches: batches, spacing: spacing, sleep: sleep) { _, batch in
            try await self.simulatorTouch(udid: udid, events: batch)
        } lift: { touch in
            await Task { try? await self.simulatorTouch(udid: udid, events: [touch]) }.value
        }
    }

    func simulatorText(udid: String, text: String, keys: [String]) async throws { try record(.text(udid, text, keys)) }
    func simulatorButton(udid: String, name: SimulatorButton) async throws { try record(.button(udid, name)) }

    func simulatorUITree(udid: String) async throws -> SimulatorUITree {
        try record(.uiTree(udid))
        return queuedTrees.isEmpty ? tree : queuedTrees.removeFirst()
    }

    func simulatorControl(udid: String, setting: SimulatorSetting, value: String) async throws {
        try record(.control(udid, setting, value))
    }

    func simulatorApp(udid: String, action: SimulatorAppAction, value: String) async throws {
        try record(.app(udid, action, value))
    }

    func simulatorFold(udid: String, angle: Double) async throws { try record(.fold(udid, angle)) }

    /// What `simulatorRotate` answers (nil = the asked orientation, else portrait, shown as is).
    var rotated: SimulatorRotated?
    func setRotated(_ rotated: SimulatorRotated?) { self.rotated = rotated }
    func simulatorRotate(udid: String, direction: SimulatorRotateDirection?, orientation: SimulatorOrientation?) async throws -> SimulatorRotated {
        try record(.rotate(udid, direction, orientation))
        let landed = orientation ?? .portrait
        return rotated ?? SimulatorRotated(orientation: landed, displayDegrees: landed.degrees)
    }

    func simulatorRecover(udid: String) async throws { try record(.recover(udid)) }
    func eraseSimulator(udid: String) async throws { try record(.erase(udid)) }

    /// What `keepSimulator` answers.
    var kept = SimulatorKept(devices: [])
    func setKept(_ kept: SimulatorKept) { self.kept = kept }
    func keepSimulator(udid: String?, minutes: Int?) async throws -> SimulatorKept {
        try record(.keep(udid, minutes))
        return kept
    }

    /// What `simulatorServices` answers.
    var servicesState = SimulatorServicesState(services: [])
    func setServicesState(_ state: SimulatorServicesState) { servicesState = state }
    func simulatorServices(set: [String: Bool], unset: [String], requires: [String]) async throws -> SimulatorServicesState {
        try record(.services(set, unset, requires))
        return servicesState
    }
}

/// An `MCPServer` running over in-memory lines: `send` a line, `next()` reads the next line it wrote.
final class MCPHarness: Sendable {
    let input: AsyncStream<Data>.Continuation
    private let outputs: AsyncStream<Data>
    let run: Task<Void, Never>
    private let iterator = IteratorBox()

    /// Holds the one iterator over `outputs` (an AsyncStream allows a single consumer).
    private actor IteratorBox {
        var iterator: AsyncStream<Data>.AsyncIterator?
        func next(from stream: AsyncStream<Data>) async -> Data? {
            var current = iterator ?? stream.makeAsyncIterator()
            let line = await current.next(isolation: self)
            iterator = current
            return line
        }
    }

    init(registry: ToolRegistry = MCPLaunch.registry, context: any ToolContext) {
        let (inputStream, input) = AsyncStream.makeStream(of: Data.self)
        let (outputs, output) = AsyncStream.makeStream(of: Data.self)
        self.input = input
        self.outputs = outputs
        let server = MCPServer(registry: registry, context: context)
        run = Task {
            await server.run(input: inputStream) { line in output.yield(line) }
            output.finish()
        }
    }

    func send(_ line: String) {
        input.yield(Data(line.utf8))
    }

    /// The next line written, decoded; nil once the server ended.
    func next() async -> JSONValue? {
        guard let line = await iterator.next(from: outputs) else { return nil }
        #expect(!line.contains(0x0A), "an output line holds a raw newline")
        #expect(line.last != 0x0A, "the server's output callback gets the line without its newline")
        return try? JSONValue.decode(line)
    }

    /// Sends a request and returns its response.
    func call(id: Int, method: String, params: String? = nil) async -> JSONValue? {
        let paramsPart = params.map { #", "params": \#($0)"# } ?? ""
        send(#"{"jsonrpc": "2.0", "id": \#(id), "method": "\#(method)"\#(paramsPart)}"#)
        return await next()
    }

    /// `tools/call` of `name` with `arguments` (JSON text).
    func callTool(id: Int, _ name: String, arguments: String = "{}") async -> (text: String?, isError: Bool?) {
        let result = await callToolResult(id: id, name, arguments: arguments)
        let text = result?["content"]?.arrayValue?.first?["text"]?.stringValue
        return (text, result?["isError"]?.boolValue)
    }

    /// `tools/call`'s whole `result` object.
    func callToolResult(id: Int, _ name: String, arguments: String = "{}") async -> JSONValue? {
        await call(id: id, method: "tools/call", params: #"{"name": "\#(name)", "arguments": \#(arguments)}"#)?["result"]
    }

    func finish() async {
        input.finish()
        await run.value
    }
}
