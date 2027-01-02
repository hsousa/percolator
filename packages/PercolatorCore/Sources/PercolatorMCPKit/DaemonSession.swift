import Foundation
import PercolatorClient
import PercolatorProtocol

/// The real `ToolContext`: a `.tool` connection to percolatord, scoped by its token to one session. Connects on first
/// use; a request whose connection dropped reconnects once and is sent again. Every failure is a `ToolError` worded
/// for the agent ("daemon unreachable", "token rejected", or the daemon's own refusal); the process carries on and the
/// next call tries again.
///
/// The session's tabs come from the scoped welcome (its own session only) and its `session.upserted` events.
///
/// Simulators (#291): the connection attaches a device lazily, on the first call that needs the daemon's hold (touch,
/// type, button, ui tree, settings, open) and keeps the hold while it stays connected (the daemon drops it when the
/// connection ends). A new connection holds nothing: the next such call attaches again and input `seq` restarts at 1
/// (the daemon keys it per connection, session, udid). Input-like calls (touch, type, button, app) are never resent
/// after a lost connection, since the first attempt may have reached the device: the agent is told to look before
/// retrying. Everything else (list, screenshot, ui tree, settings, open, close) is resent once like the browser calls.
public actor DaemonSession: ToolContext {
    typealias Connector = @Sendable () async throws -> (DaemonClient, Welcome)

    private let connector: Connector
    private let sessionID: SessionID
    private let tabWait: Duration
    private let bootWait: Duration
    private let bootPoll: Duration
    private var client: DaemonClient?
    /// udid → the last input `seq` sent; an entry = the current connection holds that simulator.
    private var holds: [String: UInt64] = [:]
    /// Touch/type/button calls run one at a time, so batches reach the daemon in `seq` order.
    private var inputBusy = false
    private var inputWaiters: [CheckedContinuation<Void, Never>] = []
    private var connecting: Task<DaemonClient, any Error>?
    private var eventsTask: Task<Void, Never>?
    private var tabs: [BrowserTab] = []
    /// The session as last seen: welcome, `session.upserted`, and answers carrying it (#67).
    private var current: Session?
    /// The host's `xcslot.simIsolation` (welcome and `host.settings`); an older daemon says nothing = on.
    private var isolation = true
    /// udid → how long ensuring it took, taken out of the boot wait of the `openSimulator` that follows.
    private var ensureSpent: [String: Duration] = [:]
    public nonisolated let agentID: AgentID?

    /// `tabWait`: how long `openBrowser` waits for the opened tab to arrive in a `session.upserted` before answering
    /// with what it asked for.
    /// `bootWait`: how long `openSimulator` waits for a booting device to report Booted.
    /// Under the 60 s tool timeout of clients such as Codex (which ignore cancellation); a longer boot answers "still
    /// booting" and the next `simulator_open` waits on.
    public static let defaultBootWait: Duration = .seconds(45)

    public init(
        socket: URL, token: String, sessionID: SessionID, agentID: AgentID? = nil, tabWait: Duration = .seconds(2),
        bootWait: Duration = defaultBootWait
    ) {
        self.init(sessionID: sessionID, agentID: agentID, tabWait: tabWait, bootWait: bootWait) {
            try await Self.connect(socket: socket, token: token)
        }
    }

    /// Tests: `connector` makes each connection (a fault-injecting transport, say).
    init(
        sessionID: SessionID, agentID: AgentID? = nil, tabWait: Duration = .seconds(2), bootWait: Duration = defaultBootWait,
        bootPoll: Duration = .milliseconds(500), connector: @escaping Connector
    ) {
        self.connector = connector
        self.sessionID = sessionID
        self.agentID = agentID
        self.tabWait = tabWait
        self.bootWait = bootWait
        self.bootPoll = bootPoll
    }

    public func openBrowser(url: String, path: String?, region: LayoutRegion?) async throws -> BrowserTab {
        let response = try await send(.browserOpen(BrowserOpenParams(sessionID: sessionID, url: url, region: region, path: path)))
        guard case .browserTab(let id) = response else { throw Self.unexpected(response) }
        let deadline = ContinuousClock.now + tabWait
        while ContinuousClock.now < deadline {
            if let tab = tabs.first(where: { $0.id == id }) { return tab }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return tabs.first { $0.id == id } ?? BrowserTab(id: id, url: url)
    }

    public func browserTabs() async throws -> [BrowserTab] {
        _ = try await connected()
        return tabs
    }

    // MARK: workspace (#67)

    public func session() async throws -> Session {
        _ = try await connected()
        guard let current, current.status != .archived else { throw ToolError("This session is archived or gone from Percolator") }
        return current
    }

    public func applyLayout(_ ops: [LayoutOp]) async throws -> Session {
        let response = try await send(.layoutApply(LayoutApplyParams(sessionID: sessionID, ops: ops)))
        guard case .session(let session) = response else { throw Self.unexpected(response) }
        await settle(on: session)
        return session
    }

    public func closeTab(_ surface: Surface, ops: [LayoutOp]) async throws {
        // A resend after a lost answer finds the tab already closed: the daemon refuses it as unknown, which is success.
        let response = try await send(.layoutApply(LayoutApplyParams(sessionID: sessionID, ops: ops))) { _ in
            self.current?.effectiveLayout.region(of: surface) == nil
        }
        if case .session(let session) = response { await settle(on: session) }
        if case .browser(let tab) = surface { tabs.removeAll { $0.id == tab } }
    }

    /// `session.rename` of this session, the title only (#612). Resent after a lost connection: the same title twice is
    /// the same rename.
    public func renameSession(title: String) async throws {
        let response = try await send(.sessionRename(SessionRenameParams(sessionID: sessionID, name: title)))
        guard case .session = response else { throw Self.unexpected(response) }
    }

    /// `session.report` of this session (#698). Resent after a lost connection: the same report twice only moves `at`. A
    /// `reportUnconfirmed` refusal (#1120) is the answer, not a failure: its message tells the agent what is left.
    public func reportSession(state: SessionOutcomeState, summary: String, confirm: Bool) async throws -> SessionReportAnswer {
        let params = SessionReportParams(sessionID: sessionID, state: state, summary: summary, confirm: confirm)
        do {
            let response = try await send(.sessionReport(params))
            guard case .session = response else { throw Self.unexpected(response) }
            return .stored
        } catch let error as ToolError where error.code == .reportUnconfirmed {
            return .unconfirmed(error.message)
        }
    }

    /// `session.spawn` from this session (#699). Answered at once: the child, or pending in the session's plan (#1069);
    /// never resent (a lost answer may hide a created child: the sidebar shows it). Daemon refusals are the tool error.
    public func spawnSession(prompt: String, base: String?, projectRoot: Bool?, provider: String?, model: String?, effort: String?, completion: String?, project: ProjectID?) async throws -> SpawnedSession {
        let params = SessionSpawnParams(
            sessionID: sessionID, prompt: prompt, base: base, projectRoot: projectRoot, provider: provider.map { ProviderID(rawValue: $0) },
            model: model, effort: effort, completion: completion, projectID: project
        )
        let response = try await send(.sessionSpawn(params), resend: false, what: "session_create", lost: .session)
        switch response {
        case .sessionCreated(let created): return .created(id: created.session.id.description, name: created.session.name)
        case .spawnPending(let pending): return .pending(planID: pending.planID)
        default: throw Self.unexpected(response)
        }
    }

    /// `session.plan` from this session (#1069). Never resent: a lost answer may hide a plan that replaced the last one.
    public func planSessions(summary: String, mode: SpawnPlanMode, items: [SpawnPlanDraftItem]) async throws -> SpawnPlan {
        let response = try await send(
            .sessionPlan(SessionPlanParams(sessionID: sessionID, summary: summary, mode: mode, items: items)),
            resend: false, what: "session_plan", lost: .session
        )
        guard case .spawnPlan(let plan) = response else { throw Self.unexpected(response) }
        return plan
    }

    /// `session.list` from this session (#701). Resent after a lost connection: it only reads.
    public func listSessions() async throws -> SessionDigests {
        let response = try await send(.sessionList(SessionListParams(sessionID: sessionID)))
        guard case .sessionDigests(let digests) = response else { throw Self.unexpected(response) }
        return digests
    }

    /// `session.send` from this session (#701). Never resent: a lost answer may hide a delivered message.
    public func sendSession(to: String?, agent: String?, text: String) async throws -> SessionSent {
        guard let target = to.map({ SessionID(string: $0) }) ?? sessionID else {
            throw ToolError("session must be a session id as session_list shows it (host:local)")
        }
        let named = try agent.map(Self.agentID)
        let response = try await send(.sessionSend(SessionSendParams(sessionID: sessionID, to: target, text: text, toAgent: named)), resend: false, what: "session_send", lost: .session)
        guard case .sessionSent(let sent) = response else { throw Self.unexpected(response) }
        return sent
    }

    /// `session.spawn` `asAgent` from this session (#1454). Never resent: a lost answer may hide an agent already added.
    public func addAgent(prompt: String, name: String?, provider: String?, model: String?, effort: String?, completion: String?) async throws -> AddedAgent {
        let params = SessionSpawnParams(
            sessionID: sessionID, prompt: prompt, provider: provider.map { ProviderID(rawValue: $0) }, model: model, effort: effort,
            completion: completion, asAgent: true, name: name)
        let response = try await send(.sessionSpawn(params), resend: false, what: "agent_create", lost: .agent)
        switch response {
        case .sessionCreated(let created):
            guard let id = created.agentID else { throw Self.unexpected(response) }
            return .created(id: id.description, name: created.session.name(of: id), problem: created.promptError?.message)
        case .spawnPending(let pending): return .pending(planID: pending.planID)
        default: throw Self.unexpected(response)
        }
    }

    /// `agent.close` (#1454). Never resent: a second close of a closed agent is refused as unknown.
    public func closeAgent(_ id: String, stopWork: Bool) async throws {
        let params = AgentCloseParams(agentID: try Self.agentID(id), force: stopWork ? true : nil)
        let response = try await send(.agentClose(params), resend: false, what: "agent_close", lost: .agent)
        guard case .session = response else { throw Self.unexpected(response) }
    }

    private static func agentID(_ raw: String) throws -> AgentID {
        guard let id = AgentID(string: raw) else { throw ToolError("agent must be an agent id as session_list shows it (host:local)") }
        return id
    }

    /// `session.stop` of a child (#702). Resent after a lost connection: a second stop of an idle session does nothing.
    public func stopSession(_ id: String) async throws {
        guard let target = SessionID(string: id) else { throw ToolError("session must be a session id as session_list shows it (host:local)") }
        let response = try await send(.sessionStop(SessionTarget(sessionID: target)))
        guard case .session = response else { throw Self.unexpected(response) }
    }

    /// `session.archive` of a child (#702), never forced. The worktree goes with it only when clean and merged; an unmerged
    /// branch or uncommitted changes (`branchUnmerged`/`workspaceDirty`) archive it with the worktree kept, and the answer
    /// says why. Never resent: a lost answer may hide an archive that already happened.
    public func archiveSession(_ id: String) async throws -> ArchivedSession {
        guard let target = SessionID(string: id) else { throw ToolError("session must be a session id as session_list shows it (host:local)") }
        func archive(removeWorktree: Bool) async throws {
            let params = SessionArchiveParams(sessionID: target, removeWorktree: removeWorktree, force: false)
            let response = try await send(.sessionArchive(params), resend: false, what: "session_archive", lost: .archive)
            guard case .session = response else { throw Self.unexpected(response) }
        }
        do {
            try await archive(removeWorktree: true)
            return ArchivedSession()
        } catch let error as ToolError where error.code == .branchUnmerged || error.code == .workspaceDirty {
            try await archive(removeWorktree: false)
            let why = error.code == .branchUnmerged ? "its branch has commits not merged into the default branch" : "it has uncommitted changes"
            return ArchivedSession(worktreeKept: "\(why) (\(BrowserPage.safeLine(error.message)))")
        }
    }

    /// `mergeQueue.submit` (#1591). Never resent: a second one could go behind the first one's push.
    public func submitToMergeQueue(verify: String?, verified: Bool, outcome: SessionOutcomeState, summary: String) async throws -> MergeQueueTicket {
        let params = MergeQueueSubmitParams(sessionID: sessionID, verify: verify, verified: verified, outcome: outcome, summary: summary)
        return try Self.ticket(await send(.mergeQueueSubmit(params), resend: false, what: "merge_queue_submit", lost: .mergeQueue))
    }

    public func mergeQueueStatus() async throws -> MergeQueueTicket {
        try Self.ticket(await send(.mergeQueueStatus(SessionTarget(sessionID: sessionID))))
    }

    public func removeFromMergeQueue() async throws -> MergeQueueTicket {
        let params = MergeQueueRemoveParams(sessionID: sessionID)
        return try Self.ticket(await send(.mergeQueueRemove(params), resend: false, what: "merge_queue_remove", lost: .mergeQueue))
    }

    private static func ticket(_ response: Response) throws -> MergeQueueTicket {
        guard case .mergeQueueTicket(let ticket) = response else { throw unexpected(response) }
        return ticket
    }

    /// `agent.compact` of the agent this server was launched for (#905); no agent id (launch without one) = a tool error.
    public func compactSession(focus: String?, minTokens: Int?, next: String?) async throws -> AgentCompactResult {
        guard let agentID else { throw ToolError("this server wasn't launched for an agent (no PERCOLATOR_MCP_AGENT), so it can't compact one") }
        let response = try await send(.agentCompact(AgentCompactParams(agentID: agentID, focus: focus, minTokens: minTokens, next: next)))
        guard case .agentCompact(let result) = response else { throw Self.unexpected(response) }
        return result
    }

    /// `disk.usage` of this session's checkout (#810). Resent after a lost connection: it only reads.
    public func diskUsage() async throws -> DiskUsage {
        let project = try await session().projectID
        let response = try await send(.diskUsage(DiskUsageParams(projectID: project, sessionID: sessionID)))
        guard case .diskUsage(let usage) = response else { throw Self.unexpected(response) }
        return usage
    }

    /// `disk.reclaim` of the declared rules over this session's checkout (#810). Only a dry run is resent: a resent prune
    /// would find the first one's deletions gone and report nothing deleted.
    public func diskPrune(dryRun: Bool) async throws -> DiskReclaimResult {
        let project = try await session().projectID
        let params = DiskReclaimParams(projectID: project, dryRun: dryRun, items: [DiskReclaimItem(kind: .automatic)], sessionID: sessionID)
        let response = try await send(.diskReclaim(params), resend: dryRun, what: "the prune", lost: .disk)
        guard case .diskReclaim(let result) = response else { throw Self.unexpected(response) }
        return result
    }

    /// `project.settings` of this session's project (#1382). Resent after a lost connection: writing the same sets and
    /// unsets again leaves the files as the first did.
    public func projectSettings(changes: [ProjectSettingKey: SettingChange], shared: Bool) async throws -> Project {
        let params = ProjectSettingsParams(sessionID: sessionID, changes: changes.isEmpty ? nil : changes, shared: shared ? true : nil)
        let response = try await send(.projectSettings(params))
        guard case .project(let project) = response else { throw Self.unexpected(response) }
        return project
    }

    /// Never resent: it runs the project's commands.
    public func testProjectSetup() async throws -> ProjectSetupTest {
        let response = try await send(.projectTestSetup(SessionTarget(sessionID: sessionID)), resend: false, what: "the setup test", lost: .setupTest)
        guard case .projectSetupTest(let test) = response else { throw Self.unexpected(response) }
        return test
    }

    /// Resent after a lost connection: the same lists record the same again.
    public func recordProjectSetup(files: [String]?, toolFiles: [String]?) async throws {
        let response = try await send(.projectRecordSetup(RecordSetupParams(sessionID: sessionID, files: files, toolFiles: toolFiles)))
        guard case .accepted = response else { throw Self.unexpected(response) }
    }

    /// `session.requestProject` from this session (#1732). Never resent: the person may have answered the first one already.
    public func requestProject(
        _ kind: ProjectRequest.Kind, path: String?, url: String?, name: String?, space: String?, location: String?, reason: String
    ) async throws -> ProjectRequested {
        let params = ProjectRequestParams(sessionID: sessionID, kind: kind, path: path, url: url, name: name, space: space, parent: location, reason: reason)
        let response = try await send(.sessionRequestProject(params), resend: false, what: "project_request", lost: .session)
        guard case .projectRequested(let requested) = response else { throw Self.unexpected(response) }
        return requested
    }

    /// `disk.skipped` of this session's project (#1734). Resent after a lost connection: it only reads.
    public func diskSkipped() async throws -> DiskSkipped {
        let response = try await send(.diskSkipped(DiskSkippedParams(projectID: try await session().projectID)))
        guard case .diskSkipped(let skipped) = response else { throw Self.unexpected(response) }
        return skipped
    }

    /// `history.search` (#1150). Resent after a lost connection: it only reads.
    public func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults {
        let response = try await send(.historySearch(params))
        guard case .historySearch(let results) = response else { throw Self.unexpected(response) }
        return results
    }

    /// `history.read` (#1150). Resent after a lost connection: it only reads.
    public func readHistory(_ params: HistoryReadParams) async throws -> HistoryReadPage {
        let response = try await send(.historyRead(params))
        guard case .historyRead(let page) = response else { throw Self.unexpected(response) }
        return page
    }

    public func reveal(_ surface: Surface) async throws {
        let response = try await send(.layoutReveal(LayoutRevealParams(sessionID: sessionID, surface: surface)))
        if case .session(let session) = response { await settle(on: session) }
    }

    public func reveal(_ surface: Surface, selection: EditorLineRange) async throws {
        let response = try await send(.layoutReveal(LayoutRevealParams(sessionID: sessionID, surface: surface, selection: selection)))
        if case .session(let session) = response { await settle(on: session) }
    }

    /// `editor.selection` (#1174). Resent after a lost connection: it only reads.
    public func editorSelections() async throws -> EditorSelections {
        let response = try await send(.editorSelection(SessionTarget(sessionID: sessionID)))
        guard case .editorSelections(let selections) = response else { throw Self.unexpected(response) }
        return selections
    }

    /// Never resent: a lost answer may have started a shell already (`workspace_layout` shows it). Waits ≤ `tabWait` for
    /// the tab to reach the cache (the answer carries no session), so the next call finds it.
    public func openTerminal(preset: String?) async throws -> TerminalInfo {
        let params = TerminalOpenParams(sessionID: sessionID, preset: preset, cols: Self.terminalCols, rows: Self.terminalRows)
        let response = try await send(.terminalOpen(params), resend: false, what: "opening the terminal", lost: .workspace)
        guard case .terminal(let info) = response else { throw Self.unexpected(response) }
        await waitForCache { $0?.effectiveLayout.region(of: .terminal(info.id)) != nil }
        return info
    }

    /// A resend refused after a lost answer is success when the first close reached the daemon: `notFound` (still being
    /// torn down), or any refusal once the cache shows the terminal gone (the daemon denies a tool a terminal its session
    /// no longer holds; waits ≤ `tabWait` for that event). Anything else is the tool's error.
    public func closeTerminal(_ id: TerminalID) async throws {
        _ = try await send(.terminalClose(TerminalTarget(terminalID: id))) { refusal in
            if refusal.code == .notFound { return true }
            await self.waitForCache { session in !(session?.terminals.contains { $0.id == id } ?? false) }
            return !(self.current?.terminals.contains { $0.id == id } ?? false)
        }
    }

    /// Resent like a layout op: the file's one tab is answered again. Waits ≤ `tabWait` for the tab to reach the cache
    /// (the answer carries no session), so the caller sees where it is.
    public func openPreview(path: String, region: LayoutRegion?) async throws -> PreviewTab {
        let response = try await send(.previewOpen(PreviewOpenParams(sessionID: sessionID, path: path, region: region)))
        guard case .previewTab(let tab) = response else { throw Self.unexpected(response) }
        await waitForCache { $0?.effectiveLayout.region(of: .preview(tab.id)) != nil }
        return tab
    }

    public func panels() async throws -> [PanelInfo] {
        let response = try await send(.panelList(PanelListParams(sessionID: sessionID)))
        guard case .panels(let panels) = response else { throw Self.unexpected(response) }
        return panels
    }

    /// Resent: `panel.open` reuses the session's tab on that panel with the same props, so a repeat opens nothing new.
    public func openPanel(name: String, props: [String: JSONValue]?, region: LayoutRegion?) async throws -> PanelTab {
        let response = try await send(.panelOpen(PanelOpenParams(sessionID: sessionID, panel: name, props: props, region: region)))
        guard case .panelTab(let tab) = response else { throw Self.unexpected(response) }
        await waitForCache { $0?.effectiveLayout.region(of: .panel(tab.id)) != nil }
        return tab
    }

    /// Never resent: the program may have run (and a callback event runs its own code).
    public func checkPanel(name: String, props: [String: JSONValue]?, state: [String: JSONValue]?, event: JSONValue?, screenshot: PanelPictureRequest?) async throws -> PanelCheckResult {
        let params = PanelCheckParams(sessionID: sessionID, panel: name, props: props, state: state, event: event, screenshot: screenshot)
        let response = try await send(.panelCheck(params), resend: false, what: "checking the panel", lost: .panel)
        guard case .panelChecked(let result) = response else { throw Self.unexpected(response) }
        return result
    }

    public func panelView(_ tab: PanelTabID) async throws -> PanelView {
        let response = try await send(.panelView(PanelTabTarget(sessionID: sessionID, tabID: tab)))
        guard case .panelView(let view) = response else { throw Self.unexpected(response) }
        return view
    }

    /// The size a terminal starts at (the app's default, `DaemonStore.openTerminal`); the window resizes it when shown.
    static let terminalCols: UInt16 = 80
    static let terminalRows: UInt16 = 24

    /// After an answer carrying the session: waits ≤ `tabWait` for the cache to show its layout. Answers never write the
    /// cache: they race the events (either may come first, `DaemonClient`) and nothing orders an answer against an
    /// event (no seq, no revision), so an older upsert would roll an adopted answer back. The cache follows only the
    /// welcome and the seq-ordered events; a layout change since (by anyone) just ends the wait at `tabWait`.
    private func settle(on answer: Session) async {
        guard answer.id == sessionID else { return }
        let layout = answer.effectiveLayout
        await waitForCache { $0?.effectiveLayout == layout }
    }

    /// Polls the event-fed cache until `done` or `tabWait` passes (cancellation ends it: the request already went).
    private func waitForCache(_ done: (Session?) -> Bool) async {
        let deadline = ContinuousClock.now + tabWait
        while !done(current), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
    }

    /// Sends `request`, reconnecting once if the connection turns out to be gone. A daemon refusal throws its message.
    /// `acceptsRefusalAfterRetry`: asked with the refusal when the resend is refused; true turns it into success
    /// (idempotent ops). `resend` false: never sent again after a lost connection (input-like); the error names `what`
    /// and says to look first.
    private func send(
        _ request: Request, resend: Bool = true, what: String = "the request", page: Bool = false, lost lostTarget: LostTarget? = nil,
        acceptsRefusalAfterRetry: ((ProtocolError) async -> Bool)? = nil
    ) async throws -> Response {
        var retried = false
        while true {
            let client = try await connected()
            let response: Response
            do {
                response = try await client.request(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                drop(client)
                if !resend { throw Self.lostInput(what, error, target: lostTarget ?? (page ? .page : .simulator)) }
                if retried { throw Self.lost(error) }
                retried = true
                continue
            }
            if case .failure(let refusal) = response {
                if retried, let accepts = acceptsRefusalAfterRetry, await accepts(refusal) { return response }
                throw Self.toolError(for: refusal)
            }
            return response
        }
    }

    /// A daemon refusal as a tool error: the message verbatim, with its code.
    static func toolError(for refusal: ProtocolError) -> ToolError {
        ToolError(refusal.message, code: refusal.code)
    }

    /// The open connection, or a new one (one connect at a time, shared by concurrent callers).
    private func connected() async throws -> DaemonClient {
        if let current = client {
            if await !current.isClosed { return current }
            drop(current)
        }
        if let connecting { return try await connecting.value }
        let task = Task { [connector] in
            defer { connecting = nil }
            let (client, welcome) = try await connector()
            adopt(client, welcome: welcome)
            return client
        }
        connecting = task
        return try await task.value
    }

    private static func connect(socket: URL, token: String) async throws -> (DaemonClient, Welcome) {
        do {
            return try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
        } catch let error as ProtocolError where error.code == .versionMismatch {
            throw ToolError("Percolator daemon version mismatch: \(error.message). Restart the agent after updating Percolator.")
        } catch let error as ProtocolError {
            throw ToolError("Percolator token rejected: \(error.message)")
        } catch {
            throw ToolError("Percolator daemon unreachable at \(socket.path): \(error)")
        }
    }

    private func adopt(_ client: DaemonClient, welcome: Welcome) {
        self.client = client
        holds = [:]
        current = welcome.snapshot.sessions.first { $0.id == sessionID }
        tabs = current?.browserTabs ?? []
        isolation = welcome.snapshot.hostSettings?.xcslotSimIsolation ?? true
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            for await sequenced in client.events {
                switch sequenced.event {
                case .sessionUpserted(let session): await self?.apply(session, from: client)
                case .browserTabState(let state): await self?.apply(state, from: client)
                case .hostSettingsUpdated(let settings): await self?.apply(settings, from: client)
                default: continue
                }
            }
        }
    }

    private func apply(_ session: Session, from source: DaemonClient) {
        guard source === client, session.id == sessionID else { return }
        current = session
        tabs = session.browserTabs ?? []
    }

    private func apply(_ settings: HostSettings, from source: DaemonClient) {
        guard source === client else { return }
        isolation = settings.xcslotSimIsolation ?? true
    }

    /// A tab's live state (#319: `agentActive`, loading, history): replaces the cached tab, if listed.
    private func apply(_ state: BrowserTabState, from source: DaemonClient) {
        guard source === client, state.sessionID == sessionID, let index = tabs.firstIndex(where: { $0.id == state.tab.id }) else { return }
        tabs[index] = state.tab
    }

    private func drop(_ dropped: DaemonClient) {
        guard dropped === client else { return }
        client = nil
        holds = [:]
        eventsTask?.cancel()
        eventsTask = nil
        Task { await dropped.close() }
    }

    /// Tests: closes the connection as if the daemon had gone away, keeping it as the current one.
    func dropConnection() async {
        await client?.close()
    }

    private static func lost(_ error: any Error) -> ToolError {
        ToolError("Percolator daemon unreachable: the connection was lost (\(error))")
    }

    /// What a call that is never resent may have reached, and the tools that check it.
    enum LostTarget {
        /// A browser tab's input (#318).
        case page
        case simulator
        case mergeQueue
        case setupTest
        /// A new terminal (#67).
        case workspace
        /// A prune (#810).
        case disk
        /// A spawned child session.
        case session
        /// An archive of a child session (#702).
        case archive
        /// An agent added to this session, or closed (#1454).
        case agent
        /// A panel check's run (#1426).
        case panel

        var name: String {
            switch self {
            case .page: "page"
            case .simulator: "simulator"
            case .workspace: "workspace"
            case .disk: "checkout"
            case .session, .archive, .agent: "daemon"
            case .panel: "panel"
            case .mergeQueue: "merge queue"
            case .setupTest: "daemon"
            }
        }

        var check: String {
            switch self {
            case .page: "browser_snapshot or browser_screenshot"
            case .simulator: "simulator_screenshot or simulator_ui_tree"
            case .workspace: "workspace_layout"
            case .disk: "disk_usage"
            case .session: "the sidebar (a created session appears there)"
            case .archive: "session_list (an archived session is gone from it)"
            case .agent: "session_list (it shows this session's agents)"
            case .mergeQueue: "merge_queue_status"
            case .setupTest: "the person (the test removes its worktree either way)"
            case .panel: "panel_check again (its program may have run)"
            }
        }
    }

    private static func lostInput(_ what: String, _ error: any Error, target: LostTarget) -> ToolError {
        ToolError("""
            The connection to Percolator was lost while sending \(what) (\(error)). It may or may not have reached the \
            \(target.name), so it wasn't sent again: check with \(target.check) before retrying.
            """)
    }

    private static let detachedMidGesture = ToolError("""
        The simulator was detached during the swipe (released, shut down or erased elsewhere), so the rest of it wasn't \
        sent: check with simulator_screenshot or simulator_ui_tree before retrying.
        """)

    private static let lostMidGesture = ToolError("""
        The connection to Percolator was lost during the swipe, so the rest of it wasn't sent: check with \
        simulator_screenshot or simulator_ui_tree before retrying.
        """)

    private static func unexpected(_ response: Response) -> ToolError {
        ToolError("Unexpected answer from the Percolator daemon: \(response)")
    }

    // MARK: browser pages (#318)

    public func browserCDP(
        tab: BrowserTabID, method: String, params: JSONValue?, resend: Bool, reads: Bool, pointer: BrowserAgentPointer?
    ) async throws -> BrowserCdpResult {
        let call = BrowserCdpParams(tabID: tab, method: method, params: params, reads: reads ? true : nil, pointer: pointer)
        let response = try await send(.browserCdp(call), resend: resend, what: Self.cdpWhat(method), page: true)
        guard case .browserCdp(let answer) = response else { throw Self.unexpected(response) }
        return answer
    }

    public func navigateBrowser(tab: BrowserTabID, url: String) async throws {
        _ = try await send(.browserNavigate(BrowserNavigateParams(tabID: tab, url: url)), resend: false, what: "the navigation", page: true)
    }

    public func browserHistory(tab: BrowserTabID, step: BrowserHistoryStep) async throws {
        let target = BrowserTabTarget(tabID: tab)
        let (request, what): (Request, String) = switch step {
        case .back: (.browserBack(target), "going back")
        case .forward: (.browserForward(target), "going forward")
        case .reload: (.browserReload(target), "the reload")
        }
        _ = try await send(request, resend: false, what: what, page: true)
    }

    /// How a lost-input error names a CDP call.
    static func cdpWhat(_ method: String) -> String {
        switch method {
        case "Input.dispatchMouseEvent": "the mouse event"
        case "Input.dispatchKeyEvent": "the key press"
        case "Input.insertText": "the typing"
        case "Runtime.evaluate", "Runtime.callFunctionOn": "the page script"
        default: "the \(method) call"
        }
    }

    // MARK: simulators (#291)

    public func simulators() async throws -> [SimulatorDevice] {
        let response = try await send(.simulatorList(SessionTarget(sessionID: sessionID)))
        guard case .simulators(let devices) = response else { throw Self.unexpected(response) }
        return devices
    }

    public func simulatorIsolation() async throws -> Bool {
        _ = try await connected()
        return isolation
    }

    /// Resent after a lost connection: a second ensure finds the first one's simulator.
    public func ensureSimulator(type: String?) async throws -> SimulatorDevice {
        let start = ContinuousClock.now
        let response = try await send(.simulatorEnsure(SimulatorEnsureParams(sessionID: sessionID, type: type)))
        guard case .simulatorDevice(let device) = response else { throw Self.unexpected(response) }
        ensureSpent[device.udid] = ContinuousClock.now - start
        return device
    }

    /// The session's own simulator this process opened last (#1256): memory only, never on the wire.
    private var currentSimulatorUDID: String?
    public func currentSimulator() async -> String? { currentSimulatorUDID }
    public func setCurrentSimulator(_ udid: String?) async { currentSimulatorUDID = udid }

    /// What is left of `wait` for a boot once the ensure before it took `spent`.
    static func bootBudget(_ wait: Duration, spent: Duration?) -> Duration { max(.zero, wait - (spent ?? .zero)) }

    /// Boots the device unless it is booted or booting, waits ≤ `bootWait` for Booted, then holds it and opens (or
    /// reuses) the session's simulator tab for it; unless `newTab`, first switches a tab on another device to it (#1349).
    public func openSimulator(udid: String, newTab: Bool) async throws -> SimulatorOpened {
        var device = try await self.device(udid)
        if device.state != .booted {
            if device.state != .booting {
                // A resend refused because the first boot went through is fine: the wait below decides.
                _ = try await send(.simulatorBoot(params(udid))) { _ in true }
            }
            device = try await waitUntilBooted(udid)
        }
        let switched = newTab ? nil : await switchTab(to: udid)
        let response: Response
        do {
            response = try await sendHeld(udid, resend: true, what: "simulator_open") { session in
                .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session, udid: udid))
            }
        } catch {
            // A failed open leaves the person's tab where it was.
            if let switched, let previous = switched.udid {
                _ = try? await send(.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: sessionID, tabID: switched.id, udid: previous)))
            }
            throw error
        }
        guard case .simulatorTab(let tab) = response else { throw Self.unexpected(response) }
        // The answer carries no session: the next open's switch and `simulator_close` read the tab from the cache.
        await waitForCache { session in
            session?.effectiveLayout.region(of: .simulator(tab)) != nil
                && session?.simulatorTabs?.contains { $0.id == tab && $0.udid?.caseInsensitiveCompare(udid) == .orderedSame } == true
        }
        var replaced: SimulatorOpened.Replaced?
        if let previous = switched?.udid, previous.caseInsensitiveCompare(udid) != .orderedSame {
            replaced = await letGo(of: previous)
        }
        return SimulatorOpened(device: device, tab: tab, replaced: replaced)
    }

    /// #1349: switches the session's tab `SimulatorTools.tabToSwitch` picks to `udid` (`simulator.openTab` then finds it)
    /// and answers it as it was (nil: none switched). Best effort: a refusal (an older daemon denies tools
    /// `setTabDevice`) leaves `simulator.openTab` to add a tab as before.
    private func switchTab(to udid: String) async -> SimulatorTab? {
        guard let session = current, let tab = SimulatorTools.tabToSwitch(in: session, to: udid, current: currentSimulatorUDID),
              (try? await send(.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: sessionID, tabID: tab.id, udid: udid)))) != nil
        else { return nil }
        return tab
    }

    /// After a switch away from `previous`: drops this connection's hold on it (on the input lane, so no gesture on it
    /// loses its hold midway; a later call attaches again), so idle shutdown can take it. Answers whether it is booted.
    private func letGo(of previous: String) async -> SimulatorOpened.Replaced {
        _ = try? await serially {
            guard holds[previous] != nil else { return }
            _ = try? await send(.simulatorDetach(params(previous)))
            holds[previous] = nil
        }
        let booted = (try? await device(previous).state) == .booted
        return SimulatorOpened.Replaced(udid: previous, booted: booted)
    }

    /// Drops this connection's hold, then shuts the device down unless it already is. Tabs untouched: `simulator_close` closes them (#1350).
    public func closeSimulator(udid: String) async throws {
        _ = try await send(.simulatorDetach(params(udid)))
        holds[udid] = nil
        guard try await device(udid).state != .shutdown else { return }
        _ = try await send(.simulatorShutdown(params(udid))) { _ in true }
    }

    public func simulatorScreenshot(udid: String) async throws -> Data {
        let response = try await send(.simulatorScreenshot(SimulatorScreenshotParams(sessionID: sessionID, udid: udid, attachTo: nil)))
        guard case .simulatorScreenshot(let shot) = response else { throw Self.unexpected(response) }
        return shot.png
    }

    public func simulatorTouch(udid: String, events: [SimulatorTouch]) async throws {
        try await serially { try await sendTouch(udid, events, reattach: true) }
    }

    /// The whole gesture holds the input lane (sleeps included), so no other touch lands between its down and up. Only
    /// the first batch may re-attach after a dropped hold: a later one would go to a hold that never saw the down, so the
    /// gesture stops there (`SimulatorGesture` lifts the finger, from its own task: it survives cancellation).
    public func simulatorGesture(udid: String, batches: [[SimulatorTouch]], spacing: Duration, sleep: @escaping SimulatorSleeper) async throws {
        try await serially {
            try await SimulatorGesture.perform(batches: batches, spacing: spacing, sleep: sleep) { index, batch in
                try await self.sendTouch(udid, batch, reattach: index == 0)
            } lift: { touch in
                await Task { try? await self.sendTouch(udid, [touch], reattach: true) }.value
            }
        }
    }

    /// One touch batch with the hold's next seq (callers hold the input lane).
    private func sendTouch(_ udid: String, _ events: [SimulatorTouch], reattach: Bool) async throws {
        _ = try await sendHeld(udid, resend: false, what: "the touch", takesSeq: true, reattach: reattach) { session, seq in
            .simulatorInput(SimulatorInputParams(sessionID: session, udid: udid, seq: seq, events: events))
        }
    }

    public func simulatorText(udid: String, text: String, keys: [String]) async throws {
        try await serially {
            _ = try await sendHeld(udid, resend: false, what: "the typing") {
                .simulatorText(SimulatorTextParams(sessionID: $0, udid: udid, text: text, keys: keys.isEmpty ? nil : keys))
            }
        }
    }

    public func simulatorButton(udid: String, name: SimulatorButton) async throws {
        try await serially {
            _ = try await sendHeld(udid, resend: false, what: "the button press") {
                .simulatorButton(SimulatorButtonParams(sessionID: $0, udid: udid, button: name))
            }
        }
    }

    public func simulatorFold(udid: String, angle: Double) async throws {
        try await serially {
            _ = try await sendHeld(udid, resend: false, what: "the fold") {
                .simulatorFold(SimulatorFoldParams(sessionID: $0, udid: udid, angle: angle))
            }
        }
    }

    public func simulatorRotate(udid: String, direction: SimulatorRotateDirection?, orientation: SimulatorOrientation?) async throws -> SimulatorRotated {
        try await serially {
            let response = try await sendHeld(udid, resend: false, what: "the rotation") {
                .simulatorRotate(SimulatorRotateParams(sessionID: $0, udid: udid, direction: direction, orientation: orientation))
            }
            guard case .simulatorRotated(let rotated) = response else { throw Self.unexpected(response) }
            return rotated
        }
    }

    public func simulatorRecover(udid: String) async throws {
        try await serially {
            _ = try await sendHeld(udid, resend: false, what: "the recovery") { .simulatorRecover(SimulatorDeviceParams(sessionID: $0, udid: udid)) }
        }
    }

    /// Idempotent (a pin only extends): resent after a lost connection.
    public func keepSimulator(udid: String?, minutes: Int?) async throws -> SimulatorKept {
        let response = try await send(.simulatorKeep(SimulatorKeepParams(sessionID: sessionID, udid: udid, minutes: minutes)), what: "simulator_keep")
        guard case .simulatorKept(let kept) = response else { throw Self.unexpected(response) }
        return kept
    }

    /// A read resends; a change doesn't (it writes a file): a lost answer says so.
    public func simulatorServices(set: [String: Bool], unset: [String], requires: [String]) async throws -> SimulatorServicesState {
        let changes = !set.isEmpty || !unset.isEmpty
        let params = SimulatorServicesParams(
            sessionID: sessionID, set: set.isEmpty ? nil : set, unset: unset.isEmpty ? nil : unset, requires: requires.isEmpty ? nil : requires)
        let response = try await send(.simulatorServices(params), resend: !changes, what: "simulator_services")
        guard case .simulatorServices(let state) = response else { throw Self.unexpected(response) }
        return state
    }

    public func eraseSimulator(udid: String) async throws {
        try await closeSimulator(udid: udid)
        do {
            _ = try await send(.simulatorErase(params(udid)), resend: false, what: "simulator_erase")
        } catch let error as ToolError {
            // The daemon checks ownership only at the erase: say the close before it already happened.
            throw ToolError("\(error.message). It was not erased but is now shut down; simulator_open boots it again.", code: error.code)
        }
    }

    public func simulatorUITree(udid: String) async throws -> SimulatorUITree {
        let response = try await sendHeld(udid, resend: true, what: "simulator_ui_tree") { .simulatorUITree(SimulatorDeviceParams(sessionID: $0, udid: udid)) }
        guard case .simulatorUITree(let tree) = response else { throw Self.unexpected(response) }
        return tree
    }

    public func simulatorControl(udid: String, setting: SimulatorSetting, value: String) async throws {
        _ = try await sendHeld(udid, resend: true, what: "simulator_settings") {
            .simulatorControl(SimulatorControlParams(sessionID: $0, udid: udid, setting: setting, value: value))
        }
    }

    public func simulatorApp(udid: String, action: SimulatorAppAction, value: String) async throws {
        _ = try await send(
            .simulatorApp(SimulatorAppParams(sessionID: sessionID, udid: udid, action: action, value: value)), resend: false, what: "simulator_app"
        )
    }

    private func params(_ udid: String) -> SimulatorDeviceParams {
        SimulatorDeviceParams(sessionID: sessionID, udid: udid)
    }

    private func device(_ udid: String) async throws -> SimulatorDevice {
        guard let device = try await simulators().first(where: { $0.udid == udid }) else {
            throw ToolError("No simulator \(udid) on this Mac: simulator_list lists them.")
        }
        return device
    }

    /// Polls until Booted, at most `bootWait` (then "still booting: call again", which waits on without a second boot).
    /// Shutdown on `shutdownPolls` consecutive polls = the boot fell through: fail now rather than wait it out.
    private func waitUntilBooted(_ udid: String) async throws -> SimulatorDevice {
        let deadline = ContinuousClock.now + Self.bootBudget(bootWait, spent: ensureSpent.removeValue(forKey: udid))
        var shutdownSeen = 0
        while true {
            let device = try await self.device(udid)
            if device.state == .booted { return device }
            shutdownSeen = device.state == .shutdown ? shutdownSeen + 1 : 0
            if shutdownSeen >= Self.shutdownPolls {
                throw ToolError("\(udid) shut down again instead of booting: check simulator_list, then call simulator_open again.")
            }
            guard ContinuousClock.now < deadline else {
                throw ToolError("\(udid) is still booting: call simulator_open again to keep waiting.")
            }
            try await Task.sleep(for: bootPoll)
        }
    }

    /// Consecutive Shutdown polls after the boot request that end the wait.
    static let shutdownPolls = 2

    /// The touch/type/button lane: one call at a time, in arrival order.
    private func serially<Value>(_ body: () async throws -> Value) async throws -> Value {
        if inputBusy {
            await withCheckedContinuation { inputWaiters.append($0) }
        } else {
            inputBusy = true
        }
        defer {
            if inputWaiters.isEmpty { inputBusy = false } else { inputWaiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await body()
    }

    private func sendHeld(_ udid: String, resend: Bool, what: String, request: (SessionID) -> Request) async throws -> Response {
        try await sendHeld(udid, resend: resend, what: what, takesSeq: false) { session, _ in request(session) }
    }

    /// Sends `request` on a connection holding `udid` (attaching first when it doesn't). `takesSeq`: the request gets the
    /// next input seq of this hold. A refusal saying the device isn't attached (the daemon dropped the hold: detached,
    /// shut down or erased elsewhere) attaches again and retries once; nothing was applied, so input may retry too.
    /// `reattach` false (a gesture's later batches): that refusal ends the call instead (`detachedMidGesture`). A lost
    /// connection before `request` went out (during the attach) always retries; after it, only with `resend`.
    private func sendHeld(
        _ udid: String, resend: Bool, what: String, takesSeq: Bool, reattach: Bool = true, request: (SessionID, UInt64) -> Request
    ) async throws -> Response {
        var retried = false
        var reattached = false
        while true {
            let client = try await connected()
            // A gesture's later batch never goes to a new hold (reconnected: the daemon dropped the old one).
            if !reattach, holds[udid] == nil { throw Self.lostMidGesture }
            do {
                try await hold(udid, on: client)
            } catch let lost as LostConnection {
                drop(client)
                if retried { throw Self.lost(lost.underlying) }
                retried = true
                continue
            }
            // A reconnect raced the attach: hold on the new connection first.
            guard client === self.client, let last = holds[udid] else { continue }
            let seq = takesSeq ? last + 1 : 0
            if takesSeq { holds[udid] = seq }
            let response: Response
            do {
                response = try await client.request(request(sessionID, seq))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                drop(client)
                if !resend { throw Self.lostInput(what, error, target: .simulator) }
                if retried { throw Self.lost(error) }
                retried = true
                continue
            }
            if case .failure(let refusal) = response {
                if refusal.code == .simulatorNotAttached, !reattached {
                    reattached = true
                    if client === self.client { holds[udid] = nil }
                    guard reattach else { throw Self.detachedMidGesture }
                    continue
                }
                throw Self.toolError(for: refusal)
            }
            return response
        }
    }

    private struct LostConnection: Error {
        let underlying: any Error
    }

    /// `simulator.attach` on `client` unless the current connection already holds `udid`. Transport errors throw
    /// `LostConnection`; a refusal its message.
    private func hold(_ udid: String, on client: DaemonClient) async throws {
        guard client !== self.client || holds[udid] == nil else { return }
        let response: Response
        do {
            response = try await client.request(.simulatorAttach(params(udid)))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LostConnection(underlying: error)
        }
        if case .failure(let refusal) = response { throw Self.toolError(for: refusal) }
        guard case .simulatorAttached = response else { throw Self.unexpected(response) }
        if client === self.client, holds[udid] == nil { holds[udid] = 0 }
    }

    /// Tests: the simulators the current connection holds, with their last input seq.
    func heldSimulators() -> [String: UInt64] {
        holds
    }

    /// Tests: input calls queued behind the one running.
    func queuedInputCount() -> Int {
        inputWaiters.count
    }
}
