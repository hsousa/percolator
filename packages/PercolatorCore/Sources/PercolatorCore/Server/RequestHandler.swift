import Foundation
import PercolatorProtocol
import SlotsClient

/// Maps one request to one response without throwing. `DaemonServer` depends on this, not the concrete handler.
public protocol RequestHandling: Sendable {
    func handle(_ request: Request) async -> Response
    /// `request` as sent on the connection `connection` names (`DaemonServer` gives each connection an id). Only
    /// requests whose effect is tied to their connection use it (`account.login` of a new account).
    func handle(_ request: Request, connection: UUID) async -> Response
    /// `request` from `connection`, which `isRemote` says came over remote access (paired device) rather than the local
    /// socket. `DaemonServer` calls this one; only `account.login` uses the locality (a remote requester can't reach this
    /// Mac's loopback). Defaults to `handle(_:connection:)`, which drops `isRemote`: fine for handlers that never serve
    /// `account.login`, but a handler wrapping another must implement this and forward `isRemote`, or a remote
    /// requester reaches the inner handler as local.
    func handle(_ request: Request, connection: UUID, isRemote: Bool) async -> Response
    /// `request` from `connection` with its `ToolScope` (a `.tool` connection: the percolator MCP server of one agent),
    /// nil for every other connection. `DaemonServer` calls this one. The default forwards to
    /// `handle(_:connection:isRemote:)` when `scope` is nil and refuses every request otherwise (fails closed: a handler
    /// that doesn't know scopes can't enforce one). Like `isRemote`, a handler wrapping another must implement this and
    /// forward `scope`, or a scoped requester reaches the inner handler unscoped.
    func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response
    /// As `handle(_:connection:isRemote:scope:)`, with `unverified` (ADR 0007, #520): a local, non-tool connection the
    /// enforcing person gate doesn't know as the person (`DaemonServer.isUnverifiedLocal`; false while the gate is off).
    /// `DaemonServer` calls this one. The default refuses an unverified caller every `browser.*` request (fails closed)
    /// and forwards the rest without the flag; a handler wrapping another must forward it.
    func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?, unverified: Bool) async -> Response
    /// Events a connection that just said hello needs to catch up on, sent to it alone before the live stream (held
    /// messages). Taken after the welcome snapshot, so an end the snapshot reflects isn't replayed.
    func pendingNotices(scope: ToolScope?) async -> [Event]
    /// Whether `request` is the person's alone right now (ADR 0005, #490): nil = open. The default is
    /// `PersonOnly.candidate` (every listed kind, either direction: fails closed); a handler wrapping another forwards it.
    func personOnly(_ request: Request) async -> PersonOnly?
    /// The connection is closing: its requests may still be in flight, and the server waits for them next. End what they
    /// wait on that only this connection could still want.
    func connectionClosing(_ connection: UUID) async
    /// The connection ended; every request it sent has returned.
    func connectionEnded(_ connection: UUID) async
    /// The Mac apps that draw panel pictures (#1427, ADR 0052); nil when this handler runs no panels.
    var panelRenderers: PanelRenderers? { get }
}

extension RequestHandling {
    public func handle(_ request: Request, connection: UUID) async -> Response { await handle(request) }
    public func handle(_ request: Request, connection: UUID, isRemote: Bool) async -> Response {
        await handle(request, connection: connection)
    }
    public func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response {
        guard scope == nil else { return .failure(ToolScope.denied(request)) }
        return await handle(request, connection: connection, isRemote: isRemote)
    }
    public func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?, unverified: Bool) async -> Response {
        // Fails closed like an unknown scope: a handler that can't tell an unverified caller from the person refuses it the
        // browser (#520) and the notes on simulators (#1648).
        if unverified, request.browserTarget != nil || request.isSimulatorNotes { return .failure(RequestHandler.personRequired(request)) }
        return await handle(request, connection: connection, isRemote: isRemote, scope: scope)
    }
    public func pendingNotices(scope: ToolScope?) async -> [Event] { [] }
    public func personOnly(_ request: Request) async -> PersonOnly? { PersonOnly.candidate(request) }
    public func connectionClosing(_ connection: UUID) async {}
    public func connectionEnded(_ connection: UUID) async {}
    public var panelRenderers: PanelRenderers? { nil }
}

/// The daemon's `RequestHandling`: routes each request to `SessionManager` / `StateStore`.
public struct RequestHandler: RequestHandling {
    let manager: SessionManager
    let store: StateStore
    let agents: AgentSupervisor
    let terminals: TerminalSupervisor
    let diffs: (any DiffSubscribing)?
    let slots: (any SlotSubscribing)?
    let files: (any FilesServing)?
    let accounts: AccountService?
    let remote: RemoteService?
    let hostID: HostID
    let gate: VersionGate
    let shutdown: ShutdownRequests?
    let linkPreviews: LinkPreviewService?
    /// Nil: this daemon doesn't report Full Disk Access (tests).
    let fullDiskAccess: FullDiskAccessProbe?
    /// Nil: simulators aren't available (tests that build a bare handler).
    let simulators: SimulatorService?
    let simulatorOwnership: SimulatorOwnership?
    /// Slimmed simulator services (#1322): `simulator.services`, the push at `simulator.ensure` and after host settings.
    let simulatorServices: SimulatorServicesSync?
    /// `simulator.setSound` (#1612); nil = nothing here mutes simulators.
    let simulatorMuter: SimulatorMuter?
    /// Video lane stream id for a `simulator.attach` from (connection, udid, session): `Daemon` passes
    /// `SimulatorLanes.allocateStreamID`; the default (bare test handlers) is a fixed video stream id.
    let simulatorStreamID: @Sendable (UUID, String, SessionID) async -> UInt32
    /// Nil: `host.setSetting` isn't available (tests that build a bare handler).
    let hostSettings: HostSettingsService?
    /// Nil: no browser service (tests that build a bare handler): tab requests answer browserUnavailable.
    let browser: BrowserService?
    /// "Restart when idle" (#494): refuses drains without a `shutdown` handler.
    let drainer: DaemonDrainer
    /// The sessions each connection shows (`session.visible`, #728). Nil: the request is accepted and ignored.
    let visibility: SessionVisibility?
    /// Nil: no `xcslot` (tests, `swift test` builds): `vmImage.*` is refused.
    let vmImages: VMImageSetup?
    /// `push.test` (#1131): `Daemon` passes `PushSender.answer`; nil (bare test handlers) refuses it.
    let pushTest: (@Sendable (PushTestParams) async -> Response)?
    /// `slots.simulatorSamples` (#1304): `Daemon` passes the booted inventory's; bare test handlers have none.
    let simulatorSamples: @Sendable (String) async -> [SlotTimelineSample]
    /// `slots.simulatorShutdown` (#1305): `Daemon` passes `SimulatorService.personShutdown`; nil (bare test handlers)
    /// refuses it.
    let simulatorShutdown: (@Sendable (String) async throws -> Void)?
    /// Pins (#1306): `simulator.keep`, `slots.simulatorKeep`, the automatic pin on `session.report`, the tool uses it
    /// counts. Nil (bare test handlers): the requests are refused, nothing is pinned.
    let simulatorKeeper: SimulatorKeeper?
    /// Panels (#1417): nil (bare test handlers) keeps panel tabs inert: any name opens, nothing runs, `panel.trust` is refused.
    let panels: PanelService?
    /// A panel's `composer.insert` of a path (#1425) stores the file here; nil (bare test handlers) refuses it.
    let attachments: AttachmentService?
    /// Nil (bare test handlers): `mergeQueue.*` is refused.
    let mergeQueue: MergeQueue?
    /// Nil (bare test handlers): `browser.notes.*` answers browserUnavailable.
    let browserNotes: BrowserNotesService?
    /// Nil (bare test handlers): `simulator.notes.*` answers simulatorUnavailable.
    let simulatorNotes: SimulatorNotesService?
    /// Nil (bare test handlers): `project.clone` is refused.
    let cloner: ProjectCloner?
    /// Nil (bare test handlers): `project.create` is refused.
    let creator: ProjectCreator?
    /// The conversations in every provider home, for `host.usedRepositories` (#1728); bare test handlers have none.
    let storedConversations: @Sendable () async -> (@Sendable ((URL) -> Bool) -> [ProviderID: [StoredConversation]])

    init(
        manager: SessionManager, store: StateStore, agents: AgentSupervisor, terminals: TerminalSupervisor,
        diffs: (any DiffSubscribing)? = nil, files: (any FilesServing)? = nil, slots: (any SlotSubscribing)? = nil,
        accounts: AccountService? = nil, remote: RemoteService? = nil, hostID: HostID, gate: VersionGate, shutdown: ShutdownRequests? = nil,
        linkPreviews: LinkPreviewService? = nil, fullDiskAccess: FullDiskAccessProbe? = nil,
        simulators: SimulatorService? = nil, simulatorOwnership: SimulatorOwnership? = nil, hostSettings: HostSettingsService? = nil, browser: BrowserService? = nil,
        visibility: SessionVisibility? = nil, vmImages: VMImageSetup? = nil, drainClock: any Clock<Duration> = ContinuousClock(),
        simulatorStreamID: @escaping @Sendable (UUID, String, SessionID) async -> UInt32 = { _, _, _ in SimulatorWire.streamFlag | 1 },
        pushTest: (@Sendable (PushTestParams) async -> Response)? = nil,
        simulatorSamples: @escaping @Sendable (String) async -> [SlotTimelineSample] = { _ in [] },
        simulatorShutdown: (@Sendable (String) async throws -> Void)? = nil,
        simulatorKeeper: SimulatorKeeper? = nil, simulatorServices: SimulatorServicesSync? = nil, simulatorMuter: SimulatorMuter? = nil, panels: PanelService? = nil,
        attachments: AttachmentService? = nil, mergeQueue: MergeQueue? = nil, browserNotes: BrowserNotesService? = nil,
        simulatorNotes: SimulatorNotesService? = nil, cloner: ProjectCloner? = nil, creator: ProjectCreator? = nil,
        storedConversations: @escaping @Sendable () async -> (@Sendable ((URL) -> Bool) -> [ProviderID: [StoredConversation]]) = { { _ in [:] } }
    ) {
        self.cloner = cloner
        self.creator = creator
        self.storedConversations = storedConversations
        self.browserNotes = browserNotes
        self.simulatorNotes = simulatorNotes
        self.mergeQueue = mergeQueue
        self.panels = panels
        self.attachments = attachments
        self.simulatorShutdown = simulatorShutdown
        self.simulatorKeeper = simulatorKeeper
        self.pushTest = pushTest
        self.simulatorSamples = simulatorSamples
        self.drainer = DaemonDrainer(
            store: store, manager: manager, canStop: { shutdown?.isHandled ?? false },
            stopDaemon: { restart in await shutdown?.stop(restart: restart, store: store) }, clock: drainClock
        )
        self.manager = manager
        self.store = store
        self.agents = agents
        self.terminals = terminals
        self.diffs = diffs
        self.slots = slots
        self.files = files
        self.accounts = accounts
        self.remote = remote
        self.hostID = hostID
        self.gate = gate
        self.shutdown = shutdown
        self.linkPreviews = linkPreviews
        self.fullDiskAccess = fullDiskAccess
        self.simulators = simulators
        self.simulatorOwnership = simulatorOwnership
        self.simulatorServices = simulatorServices
        self.simulatorMuter = simulatorMuter
        self.simulatorStreamID = simulatorStreamID
        self.hostSettings = hostSettings
        self.browser = browser
        self.visibility = visibility
        self.vmImages = vmImages
    }

    public func handle(_ request: Request) async -> Response {
        await route(request, connection: nil, isRemote: false)
    }

    public func handle(_ request: Request, connection: UUID) async -> Response {
        await route(request, connection: connection, isRemote: false)
    }

    public func handle(_ request: Request, connection: UUID, isRemote: Bool) async -> Response {
        await route(request, connection: connection, isRemote: isRemote)
    }

    /// A scoped (`.tool`) connection's request reaches `route` only if `allows` names it; otherwise it is denied before
    /// anything is looked up or changed.
    public func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response {
        await handle(request, connection: connection, isRemote: isRemote, scope: scope, unverified: false)
    }

    public func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?, unverified: Bool) async -> Response {
        if let scope, let history = await toolHistory(request, scope: scope) { return history }
        if let scope, let settings = await toolProjectSettings(request, scope: scope) { return settings }
        if let scope, let answer = await toolSetupChat(request, scope: scope) { return answer }
        if let scope, await !allows(request, for: scope) { return .failure(ToolScope.denied(request)) }
        if let scope, let refusal = await toolPanelCheckRefusal(request, scope: scope) { return .failure(refusal) }
        return await route(request, connection: connection, isRemote: isRemote, tool: scope, unverified: unverified && scope == nil)
    }

    public var panelRenderers: PanelRenderers? { panels?.renderers }

    public func connectionEnded(_ connection: UUID) async {
        visibility?.drop(connection)
        await accounts?.connectionEnded(connection)
        await simulators?.connectionEnded(connection)
        await browser?.connectionEnded(connection)
    }

    /// `tool`: the scope of a scoped (`.tool`) connection (its simulator attach starts no frame ring). `unverified`: a local non-tool
    /// caller that isn't the person (#520; only the browser requests read it).
    private func route(_ request: Request, connection: UUID?, isRemote: Bool, tool: ToolScope? = nil, unverified: Bool = false) async -> Response {
        do {
            switch request {
            case .hello(let hello):
                return await welcome(hello)
            case .projectAdd, .projectTrust, .projectSetTrust, .projectTrustFile, .projectBranches, .projectRename, .projectRemove,
                .projectOpenWorkspace, .projectResetName, .projectSetUp, .projectDismissSetup, .projectDismissSetupChange,
                .projectUpdateSetting, .projectSetPanelSetting, .projectSetDefaultAccount, .projectSetDefault, .projectClone, .projectCancelClone,
                .projectCreate, .sessionRequestProject, .sessionAnswerProjectRequest:
                return try await handleProject(request, tool: tool)
            case .sidebarApply(let params): return .sidebarLayout(try await manager.applySidebar(params))
            case .projectIconImage(let params): return .projectIconImage(try await iconImage(params))
            case .projectImportIcon(let params): return .projectIconImported(try await importIcon(params))
            case .projectIconCandidates(let params): return .projectIconCandidates(try await iconCandidates(params))
            case .mergeQueueSubmit, .mergeQueueStatus, .mergeQueueRemove, .mergeQueuePause, .mergeQueueResume, .mergeQueueLog,
                .mergeQueueAnswerConsent, .mergeQueueForgetConsent, .mergeQueueSetArchiveWhenLanded, .mergeQueueUpdateFolder:
                return try await handleMergeQueue(request, tool: tool)
            case .projectEmptyWorktreePool(let params):
                return .worktreePool(try await manager.emptyWorktreePool(params.projectID))
            case .projectSimulatorServices(let params):
                return .simulatorServices(try await projectSimulatorServicesState(params))
            case .projectSettings, .projectTestSetup, .projectRecordSetup:
                // #1382: tool connections are answered by `toolProjectSettings`; the person writes with `project.updateSetting`.
                return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is for agent tools"))
            case .diskUsage, .diskSkipped, .diskReclaim:
                return try await handleDisk(request)
            case .hostBrowse, .hostCheckDestination, .hostRepositories, .hostUsedRepositories:
                return try await handleHostFolders(request)
            case .sessionCreate(let params):
                return .sessionCreated(try await manager.createSession(params))
            case .sessionFork(let params):
                return .sessionCreated(try await manager.forkSession(params))
            case .sessionRename(let params):
                return .session(try await manager.renameSession(params))
            case .sessionReport(let params):
                let reported = try await manager.reportSession(params, agent: tool?.agentID)
                // Its simulators stay up for the person to look at (#1306); never delays the answer.
                if let simulatorKeeper { Task { await simulatorKeeper.pinAutomatically(session: params.sessionID) } }
                return .session(reported)
            case .sessionSpawn(let params):
                // Only a tool's agent spawns (`allows` pins its own session); the person and the apps never send it.
                guard tool != nil else { return .failure(ProtocolError(code: .permissionDenied, message: "session.spawn is only for an agent's tool")) }
                switch try await manager.spawnSession(params, agent: tool?.agentID) {
                case .created(let created): return .sessionCreated(created)
                case .pending(let pending): return .spawnPending(pending)
                }
            case .sessionPlan(let params):
                guard tool != nil else { return .failure(ProtocolError(code: .permissionDenied, message: "session.plan is only for an agent's tool")) }
                return .spawnPlan(try await manager.planSessions(params, agent: tool?.agentID))
            case .sessionList(let params):
                guard tool != nil else { return .failure(ProtocolError(code: .permissionDenied, message: "session.list is only for an agent's tool")) }
                return .sessionDigests(try await manager.listSessions(for: params.sessionID, agent: tool?.agentID))
            case .sessionSend(let params):
                guard tool != nil else { return .failure(ProtocolError(code: .permissionDenied, message: "session.send is only for an agent's tool")) }
                return .sessionSent(try await manager.sendSessionMessage(params, agent: tool?.agentID))
            // Shim for apps from before ADR 0062: no message is held any more.
            case .heldMessageAnswer: return .failure(ProtocolError(code: .notFound, message: "No such held message"))
            case .sessionPlanAnswer(let params):
                // Person-only (`PersonOnly.candidate`): the gate admitted it.
                try await manager.answerPlan(params)
                return .accepted
            case .sessionRevokePlan(let target):
                return .session(try await manager.revokePlan(target.sessionID))
            case .projectSetPlanApproval(let params):
                return .project(try await manager.setProjectPlanApproval(params))
            case .sessionDetach(let target):
                return .session(try await manager.detachSession(target.sessionID))
            case .sessionStop(let target):
                return .session(try await manager.stopSession(target.sessionID))
            case .linkPreview(let params):
                return .linkPreview(try await linkPreview(params.url))
            case .sessionPreviewWorkspace(let params):
                return .workspacePreview(try await manager.previewWorkspace(params))
            case .sessionArchive(let params): return .session(try await archiveSession(params, byTool: (tool != nil)))
            case .sessionUnarchive(let target):
                return .session(try await manager.unarchiveSession(target))
            case .layoutApply(let params): return .session(try await applyLayout(params, byAgent: tool != nil || unverified))
            case .layoutReveal(let params): return .session(try await manager.revealTab(params))
            case .browserOpen, .browserSetAppearance, .browserSetKeepAwake, .browserSleepPicture, .browserFind, .browserSetHeld, .browserNavigate, .browserBack, .browserForward, .browserReload, .browserGeometry,
                .browserInput, .browserZoom, .browserControl, .browserViewerAttach, .browserNativeAnswer,
                .browserMediaAttach, .browserMediaDetach, .browserCdp, .browserInspectorOpen, .browserInspectorClose,
                .browserNotesLookup, .browserNotesList, .browserNotesAdd, .browserNotesEdit, .browserNotesRemove, .browserNotesClear,
                .browserNotesSetAgent, .browserNotesSend:
                return try await handleBrowser(request, tool: tool, unverified: unverified, connection: connection, isRemote: isRemote)
            case .browserSitesList, .browserSitesRevoke, .browserSitesAnswer, .browserSitesClear:
                return try await handleBrowserSites(request, isTool: tool != nil)
            case .personApprovalAnswer:
                // Answered by the person gate (`PersonConnections.admit`); without one nothing raises approvals.
                return .failure(ProtocolError(code: .notFound, message: "No such approval"))
            case .agentPrompt, .agentInterrupt, .agentRespond, .agentHistory, .agentToolResults, .historySearch, .historyRead, .agentClear,
                .agentCreate, .agentClose, .agentReopen, .agentRename, .agentSetProvider, .agentSetSettings, .agentCompact, .taskOutput, .taskStop:
                return try await handleAgent(request, tool: tool, unverified: unverified)
            case .agentSubscribe, .agentUnsubscribe, .terminalSubscribe, .terminalUnsubscribe, .diffSubscribe, .diffUnsubscribe, .filesSubscribe,
                .filesUnsubscribe, .filesWatch, .filesUnwatch, .editorOpen, .editorEdit, .editorClose, .editorSaveCopy, .editorSelect, .portsSubscribe, .portsUnsubscribe, .slotsSubscribe, .slotsUnsubscribe,
                .slotsFollow, .slotsUnfollow, .sub, .unsub, .notificationsSubscribe, .clientActivity,
                .attachmentBegin, .attachmentFinish, .attachmentCancel, .attachmentRead, .attachmentDerive, .simulatorSubscribe, .simulatorUnsubscribe:
                // Connection-scoped; DaemonServer handles these itself.
                return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is handled by the server"))
            case .attachmentMovePending(let params):
                try await agents.movePendingAttachments(params)
                return .accepted
            case .attachmentDiscardPending(let params):
                try await agents.discardPendingAttachments(params)
                return .accepted
            case .slotsPrioritize, .slotsCancel, .slotsTimelines:
                return try await handleSlots(request)
            case .slotsSimulatorSamples(let params):
                return .slotSimulatorSamples(await simulatorSamples(params.udid))
            case .slotsSimulatorShutdown, .slotsSimulatorKeep, .slotsSimulatorScreenshot:
                return try await handleSlotSimulator(request)
            case .simulatorList, .simulatorBoot, .simulatorShutdown, .simulatorAttach, .simulatorDetach, .simulatorControl,
                .simulatorInput, .simulatorPointer, .simulatorScreenshot, .simulatorScreenshotRead, .simulatorRecover, .simulatorButton, .simulatorRotate,
                .simulatorErase, .simulatorUITree, .simulatorApp, .simulatorText, .simulatorFold, .simulatorFrameImage, .simulatorEnsure,
                .simulatorKeep, .simulatorServices, .simulatorSetSound:
                return try await handleSimulator(request, connection: connection, isRemote: isRemote, isTool: tool != nil)
            case .simulatorOpenTab, .simulatorSetTabDevice: return try await handleSimulatorTab(request, tool: tool)
            case .simulatorNotesList, .simulatorNotesAdd, .simulatorNotesEdit, .simulatorNotesRemove, .simulatorNotesClear,
                .simulatorNotesSetAgent, .simulatorNotesSend:
                return try await handleSimulatorNotes(request, isTool: tool != nil, unverified: unverified, connection: connection)
            case .previewOpen(let params): return try await openPreview(params, isTool: tool != nil)
            case .panelOpen, .panelSetState, .panelView, .panelAct, .panelTrust, .panelRefresh, .panelList, .panelCheck, .panelChoices, .panelRenderAnswer, .panelCatalog,
                 .panelCustomize, .panelCompare, .panelKeepCustomized, .panelResetToBundled, .panelImage, .panelSetImageHost, .panelSetColumns:
                return try await handlePanel(request, connection: connection)
            case .terminalOpen(let params): return .terminal(try await manager.openTerminal(params))
            case .terminalRestart(let params):
                return .terminal(try await manager.restartTerminal(params))
            case .terminalClose(let target):
                try await manager.closeTerminal(target.terminalID)
                return .accepted
            case .terminalResize(let params):
                try await terminals.resize(params.terminalID, cols: params.cols, rows: params.rows)
                return .accepted
            case .terminalTheme(let params): return try await terminalTheme(params)
            case .sessionMarkSeen(let target):
                return .session(try await manager.markSeen(target))
            case .sessionRunSetup(let target):
                // Tools denied (not in `allows`): it runs the project's setup command.
                return .session(try await manager.runSetup(target))
            case .sessionVisible(let params):
                // Unknown ids are harmless (nothing refreshes for them); a remote peer needs no `sub`: it only orders git work.
                if let connection { visibility?.set(params.sessionIDs, panelTabs: params.panelTabIDs ?? [], for: connection) }
                return .accepted
            case .diffFile(let params):
                guard let diffs else { return .failure(ProtocolError(code: .invalidRequest, message: "Diffs aren't available")) }
                return .diffFile(try await diffs.file(
                    params.sessionID, path: params.path, target: DiffTarget(scope: params.scope, commit: params.commit)
                ))
            case .diffBlob(let params):
                // A remote's topic is checked by `DaemonServer` first (#1153).
                guard let diffs else { return .failure(ProtocolError(code: .invalidRequest, message: "Diffs aren't available")) }
                return .diffBlob(try await diffs.blob(
                    params.sessionID, path: params.path, side: params.side, sizeOnly: params.sizeOnly == true,
                    target: DiffTarget(scope: params.scope, commit: params.commit)
                ))
            case .diffCommit(let params):
                // A remote's topic is checked by `DaemonServer` first (#1154).
                guard let diffs else { return .failure(ProtocolError(code: .invalidRequest, message: "Diffs aren't available")) }
                return .diffSummary(try await diffs.commit(params.sessionID, sha: params.sha))
            case .filesList, .filesRead, .filesSearch, .filesReadRange, .editorSelection:
                return try await routeFiles(request)
            case .agentQueueSendNow, .agentQueueCancel, .agentQueueTake:
                return try await handleQueue(request)
            case .sessionSetAccount(let params):
                return .session(try await manager.setSessionAccount(params))
            case .projectSetXcode(let params):
                return .project(try await manager.setProjectXcode(params))
            case .projectSetUITestsScreen(let params):
                return .project(try await manager.setProjectUITestsScreen(params))
            case .sessionSetXcode(let params):
                return .session(try await manager.setSessionXcode(params))
            case .xcodeList:
                return .xcodes(try await manager.listXcodes())
            case .pairingApprove, .pairingDeny, .deviceList, .deviceRevoke, .remoteStatus, .remoteConfigure, .remoteInterfaces, .invitationCreate, .invitationCancel:
                return await handleRemote(request)
            case .pushRegister, .pushUnregister:
                // A paired device's are answered by the server (`DaemonServer.push`); a local or tool connection has no phone.
                return .failure(RemoteService.pushNeedsDevice(request))
            case .pushTest(let params):
                guard let pushTest else { return .failure(Self.pushUnavailable) }
                return await pushTest(params)
            case .hostCheckAccess:
                return await checkFullDiskAccess()
            case .vmImageStatus, .vmImageSetup, .vmImageCancel, .vmImageDelete:
                return try await handleVMImage(request)
            case .providersCheck:
                return .providers(await agents.checkProviders())
            case .slashCommandUsed(let params):
                guard HostCacheStore.isUsableCommandName(params.name) else {
                    return .failure(ProtocolError(code: .invalidRequest, message: "That isn't a slash command name"))
                }
                await agents.recordSlashCommandUse(params.name, provider: params.provider)
                return .accepted
            case .hostSetSetting(let params):
                let answer = try await setHostSetting(params)
                // The global layer may have moved simulators' services (#1322); never waited on.
                if let simulatorServices { Task { await simulatorServices.syncAll() } }
                return answer
            case .hostSetUserShims(let params):
                guard let hostSettings else { return .failure(ProtocolError(code: .invalidRequest, message: "Host settings aren't available")) }
                try await hostSettings.setUserShims(installed: params.installed)
                return .accepted
            case .daemonShutdown, .daemonCancelDrain:
                return await daemonLifecycle(request)
            case .accountList, .accountCreate, .accountRename, .accountRemove, .accountRefresh, .accountLogin, .accountLoginSubmitCode, .accountLoginCancel,
                .accountSetDefault, .usageRefresh:
                guard let accounts else { return .failure(ProtocolError(code: .invalidRequest, message: "Accounts aren't available")) }
                return try await handle(request, accounts: accounts, connection: connection, isRemote: isRemote)
            }
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }

    /// An agent's turns, history (and the search over every stored one), provider and settings, and its background tasks.
    private func handleAgent(_ request: Request, tool: ToolScope?, unverified: Bool) async throws -> Response {
        // Only the person opens a setup chat's settings writes (#1383), and only with what was accepted.
        let isPerson = tool == nil && !unverified
        switch request {
        case .agentPrompt(let params):
            try await manager.prompt(params)
            if isPerson { await manager.notePersonAnswered(params.agentID) }
            return .accepted
        case .agentInterrupt(let target):
            await manager.stopSetupTest(askedBy: target.agentID)
            try await agents.interrupt(target.agentID)
            return .accepted
        case .agentRespond(let params):
            try await agents.respond(to: params.requestID, from: params.agentID, with: params.decision)
            if isPerson, case .answers(let answers) = params.decision, answers.contains(where: \.saysSomething) {
                await manager.notePersonAnswered(params.agentID)
            }
            return .accepted
        case .agentHistory(let params):
            return .history(try await agents.history(params.agentID, before: params.before, limit: params.limit,
                                                      leavingOutResults: params.leavesOutResults))
        case .agentToolResults(let params):
            return .toolResults(try await agents.toolResults(params))
        case .historySearch(let params):
            return .historySearch(await named(try await agents.searchHistory(params)))
        case .historyRead(let params):
            return .historyRead(await named(try await agents.readHistory(params).page))
        case .agentClear(let target):
            return .agent(try await manager.clearAgent(target))
        case .agentCreate(let params):
            return .sessionCreated(try await manager.createAgent(params))
        case .agentClose(let params):
            return .session(try await manager.closeAgent(params, by: tool?.agentID))
        case .agentReopen(let target):
            return .session(try await manager.reopenAgent(target))
        case .agentRename(let params):
            return .session(try await manager.renameAgent(params))
        case .agentSetProvider(let params):
            return .agent(try await manager.setAgentProvider(params))
        case .agentSetSettings(let params):
            return .agent(try await manager.setAgentSettings(params))
        case .agentCompact(let params):
            return .agentCompact(try await manager.compactAgent(params))
        case .taskOutput(let params):
            return .taskOutput(try await agents.taskOutput(params.agentID, taskID: params.taskID, offset: params.offset))
        case .taskStop(let params):
            try await agents.stopTask(params.agentID, taskID: params.taskID)
            return .accepted
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is not an agent request"))
        }
    }

    /// An agent's prompt queue: send now, cancel, take.
    private func handleQueue(_ request: Request) async throws -> Response {
        switch request {
        case .agentQueueSendNow(let target):
            try await manager.queueSendNow(target)
            return .accepted
        case .agentQueueCancel(let target):
            try await manager.queueCancel(target)
            return .accepted
        case .agentQueueTake(let target):
            return .queueTaken(try await manager.queueTake(target))
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is not a queue request"))
        }
    }

    /// A hello's answer: the welcome, or the version mismatch.
    private func welcome(_ hello: Hello) async -> Response {
        guard gate.accepts(hello) else {
            // Only the local socket is counted; a remote connection (paired: an unpaired one is refused before it
            // gets here), or any hello not stamped "local", gets versions only (fails closed).
            // `transport` is stamped by `DaemonServer` from how the connection was adopted, never the client's claim.
            // A tool (scoped) hello never sees host-wide live work either.
            guard hello.transport == ConnectionKind.localTransportName, hello.clientKind != .tool else {
                return .failure(gate.mismatch(for: hello, live: nil))
            }
            // Another version's app asks this daemon to restart once idle (ADR 0006): local, non-tool hellos only.
            // One under way (maybe a quit) is left as it is.
            if hello.restartWhenIdle == true, await !drainer.isDraining { await drainer.begin(.restart) }
            // Counted only on a mismatch: the person deciding whether to restart the daemon sees what would stop.
            let snapshot = await store.welcomeState().snapshot
            return .failure(gate.mismatch(for: hello, live: LiveWork.count(in: snapshot), drain: snapshot.drain))
        }
        // A tool's hello (`DaemonServer` filters its snapshot to its scope) touches no host state: no provider refresh, no probe.
        if hello.clientKind != .tool {
            // Before the snapshot and its watermark: a change publishes now, so the welcome already reflects it. From
            // the environment known now: a hello never waits on a login-shell capture (one that is due runs behind it).
            await agents.refreshProviders()
            // Re-probed on every hello: a grant made since shows without a restart (TCC checks each open).
            if let fullDiskAccess { await store.setFullDiskAccess(fullDiskAccess.check()) }
            // Likewise: Apple Intelligence turned on, user shims installed, or `config.json` edited by hand since.
            await hostSettings?.refresh()
        }
        let state = await store.welcomeState()
        // Only the person's local apps restart the daemon (#1259): never a remote device or a tool.
        let local = hello.transport == ConnectionKind.localTransportName && hello.clientKind != .tool
        return .welcome(Welcome(
            protocolVersion: gate.protocolVersion, daemonVersion: gate.daemonVersion, hostID: hostID, snapshot: state.snapshot,
            seq: state.seq, epoch: state.epoch, minimumPeer: gate.minimumPeer, staleExecutable: local && gate.staleExecutable()
        ))
    }

    /// The allowlist of a scoped (`.tool`) connection. Default deny: a request kind not listed here, including any added
    /// later, is refused. Allowed: the agent browser tools' requests (`allowsBrowser`); `layout.apply` on its own session
    /// whose ops (at least one) all pass `toolMayApply`; `layout.reveal` and `preview.open` (#475) of its own session (#67, ADR 0001);
    /// `terminal.open` in its own session (shell or preset, the params carry no command) and `terminal.close` of a
    /// terminal its session holds; read-only `diff.file`/`files.*`/`editor.selection` of its own session; the agent
    /// simulator tools' requests (`allowsSimulator`); `disk.usage` and `disk.reclaim` (`automatic` items only) scoped to its
    /// own session (#810, ADR 0018); `disk.skipped` of its session's project (#1734); `agent.compact` of its own agent (#905); `panel.list|check|open|view` of its own session (#1426). `history.search`/`history.read` never reach
    /// here: `toolHistory` judges them first (ADR 0037).
    private func allows(_ request: Request, for scope: ToolScope) async -> Bool {
        if request.simulatorSessionID != nil { return await allowsSimulator(request, for: scope) }
        if let target = request.browserTarget { return await allowsBrowser(request, target: target, for: scope) }
        switch request {
        case .layoutApply(let params):
            guard params.sessionID == scope.sessionID, !params.ops.isEmpty, let session = await store.session(scope.sessionID) else { return false }
            return Self.toolMayApply(params.ops, in: session, agent: scope.agentID)
        case .layoutReveal(let params):
            return params.sessionID == scope.sessionID
        case .sessionRename(let params):
            // `session_rename` (#612): its own session's title only; a branch rename could break the agent's git work.
            return params.sessionID == scope.sessionID && params.branch == nil
        case .sessionReport(let params):
            // `session_report` (#698): its own session's outcome only.
            return params.sessionID == scope.sessionID
        case .sessionList(let params):
            // `session_list` (#701): asked from its own session; the answer reaches the whole host (metadata only).
            return params.sessionID == scope.sessionID
        case .sessionSend(let params):
            // `session_send` (#701): sent from its own session; reaches any live session on the host.
            return params.sessionID == scope.sessionID
        case .sessionStop(let target):
            // `session_stop` (#702): a child this session created, still attached.
            return await store.session(target.sessionID)?.parentID == scope.sessionID
        case .sessionArchive(let params):
            // `session_archive` (#702): the same children, never forced and never stopping work (`session_stop` first), and
            // never archiving or forcing their children (#1268; depth 1: they have none).
            guard !params.force, params.stopWork != true, params.children != .archive, params.forceChildren != true,
                  // Nor taking the child's work out of the merge queue: that is the child's own or the person's.
                  params.removeFromQueue != true else { return false }
            return await store.session(params.sessionID)?.parentID == scope.sessionID
        case .mergeQueueSubmit(let params):
            // The merge queue tools (#1591): its own session's work. Everything else of the queue is the person's.
            return params.sessionID == scope.sessionID
        case .mergeQueueStatus(let target):
            return target.sessionID == scope.sessionID
        case .mergeQueueRemove(let params):
            return params.sessionID == scope.sessionID
        case .sessionSpawn(let params):
            // `session_create` (#699): spawned from its own session only (the daemon refuses a child, asks the person).
            return params.sessionID == scope.sessionID
        case .sessionPlan(let params):
            // `session_plan` (#1069): the calling session's own plan only.
            return params.sessionID == scope.sessionID
        case .sessionRequestProject(let params):
            // `project_request` (#1732, ADR 0078): asks from its own session; the answer is the person's.
            return params.sessionID == scope.sessionID
        case .agentClose(let params):
            // `agent_close` (#1454, ADR 0056): an agent of its own session that the calling one added.
            return await store.session(scope.sessionID)?.agents.first { $0.id == params.agentID }?.addedBy == scope.agentID
        case .agentCompact(let params):
            // `session_compact` (#905): the calling agent's own conversation only.
            return params.agentID == scope.agentID
        case .previewOpen(let params):
            return params.sessionID == scope.sessionID
        case .panelList(let params):
            // The panel tools (#1426): list, check, open and read its own session's panels; never a click, approval, state or
            // rerun (ADR 0050: a tool never reaches a verb).
            return params.sessionID == scope.sessionID
        case .panelCheck(let params):
            return params.sessionID == scope.sessionID
        case .panelOpen(let params):
            return params.sessionID == scope.sessionID
        case .panelView(let target):
            return target.sessionID == scope.sessionID
        case .terminalOpen(let params):
            return params.sessionID == scope.sessionID
        case .terminalClose(let target):
            return await store.session(containingTerminal: target.terminalID)?.id == scope.sessionID
        case .diffFile(let params):
            return params.sessionID == scope.sessionID
        case .filesList(let params), .filesRead(let params):
            return params.sessionID == scope.sessionID
        case .editorSelection(let target):
            // `editor_selection` (#1174): its own session's editor selections; no consent (agents already read the files).
            return target.sessionID == scope.sessionID
        case .filesSearch(let params):
            return params.sessionID == scope.sessionID
        case .diskUsage(let params):
            // ADR 0018: its own session's checkout only, never the project's answer.
            guard params.sessionID == scope.sessionID else { return false }
            return await store.session(scope.sessionID)?.projectID == params.projectID
        case .diskSkipped(let params):
            // Names only, for `project_settings` (#1734): the project whose rules it may read and write.
            return await store.session(scope.sessionID)?.projectID == params.projectID
        case .diskReclaim(let params):
            // ADR 0018: the declared rules over its own checkout only; free slots, held-slot build output and simulator
            // caches stay the person's.
            guard params.sessionID == scope.sessionID, let items = params.items, !items.isEmpty,
                  items.allSatisfy({ $0.kind == .automatic }) else { return false }
            return await store.session(scope.sessionID)?.projectID == params.projectID
        default:
            return false
        }
    }

    /// A tool's `layout.apply` batch (#67, ADR 0001): each op checked against the layout as the ops before it leave it
    /// (an `openTab` of an open tab moves it, so a batch opening the same tasks tab twice would move it).
    static func toolMayApply(_ ops: [LayoutOp], in session: Session, agent: AgentID) -> Bool {
        var layout = session.effectiveLayout
        for op in ops {
            guard toolMayApply(op, in: session, layout: layout, agent: agent) else { return false }
            // An op the daemon will refuse fails the whole batch there; the rest is still checked against this layout.
            layout = (try? LayoutEngine.apply(op, to: layout, in: session)) ?? layout
        }
        return true
    }

    /// One op of a tool's batch, against `layout` (the session's as the batch's earlier ops leave it). Open: diff, files,
    /// the tool's own agent's tasks while not open (opening an open tab moves it), a browser/simulator/preview tab the session
    /// holds (terminals open through `terminal.open`). Move: any of those plus terminals, settings and home. Close:
    /// like open, minus tasks (terminals close through `terminal.close`, which ends the shell). Region size and collapse:
    /// always. Agent and tasks tabs are never closed or moved, and settings and surface kinds this daemon doesn't know are never opened or closed (a new `Surface`
    /// kind decides here).
    static func toolMayApply(_ op: LayoutOp, in session: Session, layout: SessionLayout, agent: AgentID) -> Bool {
        func holds(_ surface: Surface) -> Bool {
            switch surface {
            case .diff, .files: true
            case .tasks(let id): id == agent && session.agents.contains { $0.id == id }
            case .browser(let id): (session.browserTabs ?? []).contains { $0.id == id }
            case .simulator(let id): (session.simulatorTabs ?? []).contains { $0.id == id }
            case .preview(let id): (session.previewTabs ?? []).contains { $0.id == id }
            case .panel(let id): (session.panelTabs ?? []).contains { $0.id == id }
            case .agent, .terminal, .settings, .unknown: false
            }
        }
        switch op {
        case .openTab(let surface, _, _):
            if case .tasks = surface, layout.region(of: surface) != nil { return false }
            return holds(surface)
        case .moveTab(let surface, _, _):
            switch surface {
            case .agent, .tasks, .unknown: return false
            case .terminal(let id): return session.terminals.contains { $0.id == id }
            case .settings: return true
            default: return holds(surface)
            }
        case .closeTab(let surface):
            if case .tasks = surface { return false }
            return holds(surface)
        case .setFraction, .setCollapsed:
            return true
        }
    }

    /// A scoped connection's `browser.*` (#319): `browser.open` in its session; navigate/back/forward/reload/cdp of a tab its
    /// session holds now (looked up per request). setAppearance, geometry, input, zoom and control are the person's: denied.
    private func allowsBrowser(_ request: Request, target: BrowserTarget, for scope: ToolScope) async -> Bool {
        switch request {
        case .browserOpen:
            return target == .session(scope.sessionID)
        case .browserNavigate, .browserBack, .browserForward, .browserReload, .browserCdp:
            guard case .tab(let tab) = target else { return false }
            return await store.session(containingBrowserTab: tab)?.id == scope.sessionID
        default:
            return false
        }
    }

    /// A scoped connection's `simulator.*` (#291): list, boot, shutdown, attach, detach, input, button, control,
    /// rotate, recover, screenshot, uiTree, app, text, fold, openTab, setTabDevice (#1349: `simulator_open` switches the
    /// session's tab), frameImage (read-only), ensure, each naming the scope's session. A screenshot's
    /// `attachTo` agent must be in that session too (tool connections skip the read loop's `simulatorRefusal`).
    /// Erase only a device the session's checkout owns (#1286: it wipes the device). Keep (#1306): none named passes (the
    /// session's own devices); a named one only when its checkout owns it or its tools used it in the last 30 min. Subscribe/unsubscribe (server
    /// streams) and `screenshot.read` (full-resolution bytes are for UI clients; a tool gets the inline copy
    /// and the attachment), `setSound` (#1612: the person's speakers) and the person's notes (#1648) stay denied.
    private func allowsSimulator(_ request: Request, for scope: ToolScope) async -> Bool {
        guard request.simulatorSessionID == scope.sessionID else { return false }
        switch request {
        case .simulatorList, .simulatorBoot, .simulatorShutdown, .simulatorAttach, .simulatorDetach, .simulatorInput, .simulatorButton,
             .simulatorControl, .simulatorUITree, .simulatorApp, .simulatorText, .simulatorFold, .simulatorRotate, .simulatorRecover,
             .simulatorOpenTab, .simulatorSetTabDevice, .simulatorFrameImage, .simulatorEnsure, .simulatorServices:
            return true
        case .simulatorErase(let params):
            guard let simulatorOwnership, let checkout = await simulatorCheckout(scope.sessionID) else { return false }
            return await simulatorOwnership.udids(of: checkout.worktree).contains(params.udid)
        // A device its checkout owns or its tools used in the last 30 min (#1306); none named = its own booted ones.
        case .simulatorKeep(let params):
            guard let udid = params.udid?.uppercased() else { return true }
            if let simulatorKeeper, await simulatorKeeper.pins.recentToolUDIDs(session: scope.sessionID).contains(udid) { return true }
            guard let simulatorOwnership, let checkout = await simulatorCheckout(scope.sessionID) else { return false }
            return await simulatorOwnership.udids(of: checkout.worktree).contains { $0.uppercased() == udid }
        case .simulatorScreenshot(let params):
            guard let agent = params.attachTo else { return true }
            return await store.session(containingAgent: agent)?.id == scope.sessionID
        default:
            return false
        }
    }

    /// `simulator.*` requests (`route` hands over only those). Plain request/response. A tool (scoped) connection reaches
    /// this only for what `allowsSimulator` names; its connection id is the holder like any client's (attach holds the
    /// device for it, `connectionEnded` releases it).
    /// `simulator.attach` hands the ring name to local connections only (`wantsRing: !isRemote`): a remote peer can't
    /// map this Mac's shared memory, and the name is never sent off the host. A tool connection's attach starts no ring
    /// (`startsRing: false`: it never reads frames, so its hold must not keep the worker's frame pump running); remote
    /// UI connections still start it (their encode lane reads it).
    private func handleSimulator(_ request: Request, connection: UUID?, isRemote: Bool, isTool: Bool) async throws -> Response {
        let response = try await runSimulator(request, connection: connection, isRemote: isRemote, isTool: isTool)
        // A tool's successful attach or held op: the session's automatic pin covers that device for 30 min (#1306).
        if isTool, !Self.isFailure(response), let simulatorKeeper, let session = request.simulatorSessionID,
           let udid = request.simulatorHeldUDID {
            await simulatorKeeper.pins.noteToolUse(session: session, udid: udid)
        }
        return response
    }

    /// The person's build-queue actions on a booted simulator (#1305, #1306); tools never reach them.
    private func handleSlotSimulator(_ request: Request) async throws -> Response {
        let unavailable = Response.failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available"))
        switch request {
        case .slotsSimulatorShutdown(let params):
            guard let simulatorShutdown else { return unavailable }
            try await simulatorShutdown(params.udid)
        case .slotsSimulatorScreenshot(let params):
            guard let simulators else { return unavailable }
            return .slotSimulatorScreenshot(try await simulators.queueScreenshot(udid: params.udid))
        case .slotsSimulatorKeep(let params):
            guard let simulatorKeeper, let simulators else { return unavailable }
            try await simulatorKeeper.personKeep(params, validator: simulators.validator)
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a build queue simulator request"))
        }
        return .accepted
    }

    private static func isFailure(_ response: Response) -> Bool {
        if case .failure = response { return true }
        return false
    }

    private func runSimulator(_ request: Request, connection: UUID?, isRemote: Bool, isTool: Bool) async throws -> Response {
        guard let simulators else { return .failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")) }
        switch request {
        case .simulatorKeep(let params):
            guard let simulatorKeeper else {
                return .failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available"))
            }
            return .simulatorKept(try await simulatorKeeper.keep(params, validator: simulators.validator))
        case .simulatorList(let target): return .simulators(await markingOwned(try await simulators.list(), session: target.sessionID))
        case .simulatorEnsure(let params): return try await ensureSimulator(params, in: simulators)
        case .simulatorServices(let params): return .simulatorServices(try await simulatorServicesState(params))
        case .simulatorSetSound(let params):
            guard let simulatorMuter else {
                return .failure(ProtocolError(code: .simulatorUnavailable, message: "This host doesn't mute simulators"))
            }
            try simulators.validator(params.udid)
            try await simulatorMuter.setSound(udid: params.udid, on: params.on)
        case .simulatorBoot(let params): try await simulators.boot(params)
        case .simulatorShutdown(let params): try await simulators.shutdown(params)
        case .simulatorAttach(let params):
            // The stream id is allocated only after a successful attach (garbage udids never grow the stream map). A
            // connection-less call (in-process tests) gets a throwaway connection id.
            var attached = try await simulators.attach(params, holder: connection ?? SimulatorService.noConnection,
                                                       wantsRing: !isRemote && !isTool, startsRing: !isTool)
            attached.streamID = await simulatorStreamID(connection ?? UUID(), params.udid, params.sessionID)
            return .simulatorAttached(attached)
        // Drops only this connection's hold; the last hold detaches (`connectionEnded` drops the rest).
        case .simulatorDetach(let params): try await simulators.release(params, holder: connection ?? SimulatorService.noConnection)
        case .simulatorControl(let params): try await simulators.control(params)
        case .simulatorInput(let params): try await simulators.input(params, connection: connection ?? SimulatorService.noConnection)
        case .simulatorPointer(let params): try await simulators.pointer(params, connection: connection ?? SimulatorService.noConnection)
        case .simulatorScreenshot(let params):
            var shot = try await simulators.screenshot(params, keepsFullCapture: !isTool)
            // The daemon's temp path is for a local client only; remote peers read chunks (`path` stays a required String).
            if isRemote { shot.full?.path = "" }
            return .simulatorScreenshot(shot)
        // Button/rotate/recover need this connection's hold on a held device; erase drops every hold (device shut down).
        // Orientation reaches clients through the ring header / lane `config`, not this reply.
        case .simulatorButton(let params): try await simulators.button(params, connection: connection ?? SimulatorService.noConnection)
        // A bare rotate (the tab's control) answers `.accepted`; one naming a turn (agent tools, 178) answers where it landed.
        case .simulatorRotate(let params):
            let rotated = try await simulators.rotate(params, connection: connection ?? SimulatorService.noConnection)
            if params.namesATurn { return .simulatorRotated(rotated) }
        case .simulatorErase(let params): try await simulators.erase(params)
        case .simulatorRecover(let params): try await simulators.recover(params, connection: connection ?? SimulatorService.noConnection)
        // Agent tools (#291): uiTree/text need this connection's hold like input; app needs a booted device only.
        case .simulatorUITree(let params):
            return .simulatorUITree(try await simulators.uiTree(params, connection: connection ?? SimulatorService.noConnection))
        case .simulatorText(let params): try await simulators.text(params, connection: connection ?? SimulatorService.noConnection)
        case .simulatorFold(let params): try await simulators.fold(params, connection: connection ?? SimulatorService.noConnection)
        case .simulatorApp(let params): try await simulators.app(params)
        // Read-only: the device must be attached (no hold check), the id one of its current frames.
        case .simulatorFrameImage(let params): return .simulatorFrameImage(try await simulators.frameImage(params))
        case .simulatorScreenshotRead(let params): return .simulatorScreenshotChunk(try await simulators.screenshotRead(params))
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a simulator request"))
        }
        return .accepted
    }

    /// `devices` with `ownedBySession` set on those registered to `session`'s checkout, and a private one's `servicesOff`;
    /// every device xcslot has a named entry for also gets its checkout's directory name and project (#1319).
    private func markingOwned(_ devices: [SimulatorDevice], session: SessionID) async -> [SimulatorDevice] {
        guard let simulatorOwnership else { return devices }
        let checkout = await simulatorCheckout(session)
        var owned: [String: SlotsSimList.Sim] = [:]
        if let checkout { owned = await simulatorOwnership.entries(of: checkout.worktree) }
        let named = await simulatorOwnership.namedEntries()
        let owners = await checkoutOwners(of: Set(named.values.map(\.worktree)))
        return devices.map { device in
            var device = device
            if let entry = owned[device.udid] {
                device.ownedBySession = true
                device.servicesOff = entry.servicesOff
            }
            if let entry = named[device.udid] {
                device.checkout = URL(fileURLWithPath: entry.worktree).lastPathComponent
                device.project = owners[entry.worktree]?.project
                device.sessionName = owners[entry.worktree]?.session
            }
            return device
        }
    }

    /// The project and session names of each of `worktrees` that has an unarchived session of this daemon (the session name
    /// only when exactly one does).
    private func checkoutOwners(of worktrees: Set<String>) async -> [String: (project: String, session: String?)] {
        guard !worktrees.isEmpty else { return [:] }
        let snapshot = await store.snapshot
        // Off the cooperative pool: a checkout's canonical path is a `realpath`.
        return await BlockingIO.runToCompletion {
            Self.checkoutOwners(of: worktrees, projects: snapshot.projects, sessions: snapshot.sessions)
        }
    }

    static func checkoutOwners(of worktrees: Set<String>, projects: [Project], sessions: [Session]) -> [String: (project: String, session: String?)] {
        let projects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var users: [String: (project: String, sessions: [String])] = [:]
        for session in sessions where session.status != .archived {
            guard let project = projects[session.projectID] else { continue }
            let worktree = CheckoutEnvironment.checkout(session: session, project: project).worktree
            guard worktrees.contains(worktree) else { continue }
            // Every project has a workspace in its folder (#1635): an unused one owns nothing.
            let names = project.isUnusedWorkspace(session) ? [] : [session.name]
            users[worktree] = (project.name, (users[worktree]?.sessions ?? []) + names)
        }
        // Sessions sharing a checkout (the project root) can't say whose device it is: no session name.
        return users.mapValues { ($0.project, $0.sessions.count == 1 ? $0.sessions[0] : nil) }
    }

    private func ensureSimulator(_ params: SimulatorEnsureParams, in simulators: SimulatorService) async throws -> Response {
        guard let simulatorOwnership else {
            return .failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available"))
        }
        guard simulatorOwnership.isolationEnabled() else {
            return .failure(ProtocolError(code: .invalidRequest, message: "simulator isolation is off"))
        }
        guard let session = await store.session(params.sessionID), session.status != .archived,
              let project = await store.project(session.projectID) else {
            return .failure(ProtocolError(code: .notFound, message: "No such session"))
        }
        var checkout = CheckoutEnvironment.checkout(session: session, project: project)
        checkout.developerDir = await manager.developerDir(session: session, project: project)
        var device = try await simulators.ensure(type: params.type, checkout: checkout, ownership: simulatorOwnership)
        // Before anything boots it: the checkout's services in its registry entry, so xcslot writes them first (#1322).
        if let simulatorServices {
            let synced = await simulatorServices.sync(worktree: checkout.worktree)
            device.servicesOff = synced.first { $0.udid == device.udid }?.off
        }
        return .simulatorDevice(device)
    }

    /// nil for an unknown or archived session.
    func simulatorCheckout(_ id: SessionID) async -> SimulatorOwnership.Checkout? {
        guard let session = await store.session(id), session.status != .archived,
              let project = await store.project(session.projectID) else { return nil }
        return CheckoutEnvironment.checkout(session: session, project: project)
    }

    /// `files.*` one-shot requests, split out of `route` to keep it within the lint length limit.
    private func routeFiles(_ request: Request) async throws -> Response {
        let unavailable = Response.failure(ProtocolError(code: .invalidRequest, message: "Files aren't available"))
        switch request {
        case .filesList(let params):
            guard let files else { return unavailable }
            return .fileListing(try await files.list(params.sessionID, path: params.path))
        case .filesRead(let params):
            guard let files else { return unavailable }
            return .fileContent(try await files.read(params.sessionID, path: params.path))
        case .filesSearch(let params):
            guard let files else { return unavailable }
            return .fileSearch(try await files.search(params.sessionID, query: params.query))
        case .filesReadRange(let params):
            guard let files else { return unavailable }
            return .fileChunk(try await files.readRange(params.sessionID, path: params.path, offset: params.offset, length: params.length))
        case .editorSelection(let target):
            guard let files else { return unavailable }
            return .editorSelections(try await files.editorSelections(target.sessionID))
        default:
            return unavailable
        }
    }

    /// `project.*` requests (`route` hands over only those).
    private func handleProject(_ request: Request, tool: ToolScope?) async throws -> Response {
        switch request {
        case .projectAdd(let params):
            return .project(try await manager.addProject(path: params.path, space: params.space))
        case .projectClone(let params):
            guard let cloner else { return .failure(ProtocolError(code: .invalidRequest, message: "Cloning isn't available")) }
            return .projectClone(try await cloner.start(url: params.url, parent: params.parent, name: params.name, space: params.space))
        case .projectCancelClone(let target):
            await cloner?.cancel(target.id)
            return .accepted
        case .sessionRequestProject(let params):
            guard tool != nil else { return .failure(ProtocolError(code: .permissionDenied, message: "session.requestProject is only for an agent's tool")) }
            return .projectRequested(try await manager.requestProject(params, agent: tool?.agentID))
        case .sessionAnswerProjectRequest(let params):
            // Person-only (`PersonOnly.candidate`), like a plan's answer.
            try await manager.answerProjectRequest(params)
            return .accepted
        case .projectCreate(let params):
            guard let creator else { return .failure(ProtocolError(code: .invalidRequest, message: "Creating projects isn't available")) }
            return .project(try await creator.create(name: params.name, parent: params.parent, git: params.git, space: params.space))
        case .projectTrust(let target):
            return .projectTrust(try await manager.projectTrust(target))
        case .projectSetTrust(let params):
            let project = try await manager.setProjectTrust(params)
            // #1417: revoking clears the approved panels; their tabs show "Approve to run" again.
            if params.hash == nil { await panels?.rerun(project: project.id) }
            return .project(project)
        case .projectTrustFile(let params):
            return .trustFile(try await manager.projectTrustFile(params))
        case .projectBranches(let params):
            return .branches(try await manager.projectBranches(params))
        case .projectRename(let params):
            return .project(try await manager.renameProject(params))
        case .projectResetName(let target):
            return .project(try await manager.resetProjectName(target))
        case .projectOpenWorkspace(let target):
            return .session(try await manager.openProjectWorkspace(target.projectID))
        case .projectSetUp(let target):
            return .sessionCreated(try await manager.setUpProject(target.projectID))
        case .projectDismissSetup(let target):
            return .project(try await manager.dismissProjectSetup(target.projectID))
        case .projectDismissSetupChange(let params):
            return .project(try await manager.dismissSetupChange(params))
        case .projectRemove(let params):
            let removal = try await manager.removeProject(params.projectID, removeWorktrees: params.removeWorktrees, force: params.force)
            // #1429: its panels' last runs go with it; their settings stay in the project's own files (ADR 0058).
            await panels?.forget(project: params.projectID)
            return .projectRemoved(removal)
        case .projectUpdateSetting(let params):
            return .project(try await manager.updateProjectSetting(params))
        case .projectSetPanelSetting(let params):
            return .project(try await manager.setPanelSetting(params))
        case .projectSetDefaultAccount(let params):
            return .project(try await manager.setProjectDefaultAccount(params))
        case .projectSetDefault(let params):
            return .project(try await manager.setProjectDefault(params))
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a project request"))
        }
    }

    /// #475: the read scope decides, and answers the stored form (one file, one tab). A tool's own open touches its path
    /// (#478, ADR 0004).
    private func openPreview(_ params: PreviewOpenParams, isTool: Bool) async throws -> Response {
        guard let files else { return .failure(ProtocolError(code: .invalidRequest, message: "File previews aren't available")) }
        let path = try await files.previewPath(params.sessionID, path: params.path, touchedByCaller: isTool)
        return .previewTab(try await manager.openPreviewTab(path: path, region: params.region, in: params.sessionID))
    }

    /// `simulator.openTab`/`setTabDevice`: tab records only (StateStore), no simulator service. Remote devices may send them
    /// once subscribed to the session (gate in `DaemonServer`).
    private func handleSimulatorTab(_ request: Request, tool: ToolScope?) async throws -> Response {
        switch request {
        case .simulatorOpenTab(let params): return .simulatorTab(try await manager.openSimulatorTab(params, openedBy: tool?.agentID))
        case .simulatorSetTabDevice(let params):
            try await manager.setSimulatorTabDevice(params)
            return .accepted
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a simulator tab request"))
        }
    }

    /// Browser host tab requests (#319). A tool (scoped) connection is the agent (`allowsBrowser` let only
    /// navigate/back/forward/reload of its own session's tabs through). An `unverified` local caller (ADR 0007, #520) acts
    /// as an agent: navigation and input with agent origin; the inspector and native prompt answers are refused. Every
    /// other connection is the person.
    private func handleBrowserLive(
        _ request: Request, tool: ToolScope?, unverified: Bool, connection: UUID?, isRemote: Bool
    ) async throws -> Response {
        let isTool = tool != nil
        // #318: CDP is the agent browser tools'; a person or a remote viewer drives the page with input. First, so a caller
        // that may never use it learns that (and not `browserUnavailable`) whether or not there is a browser service.
        if case .browserCdp = request, !isTool { return .failure(Self.agentToolsOnly(request)) }
        // #416: the inspector is the person's (the allowlist already denies a tool scope; this is the second line).
        if case .browserFind = request, isTool { return .failure(Self.personOnly(request)) }
        if case .browserSetHeld = request, isTool { return .failure(Self.personOnly(request)) }
        if request.isBrowserInspector, isTool { return .failure(Self.personOnly(request)) }
        if unverified, request.isBrowserPersonsAlone { return .failure(Self.personRequired(request)) }
        guard let browser else { return .failure(ProtocolError(code: .browserUnavailable, message: "The browser isn't available")) }
        let origin: BrowserNavigationOrigin = isTool || unverified ? .agent : .person
        switch request {
        case .browserNavigate(let params): try await browser.navigate(try await resolvingPath(params), origin: origin, agent: tool?.agentID)
        case .browserBack(let target): try await browser.back(target, origin: origin, agent: tool?.agentID)
        case .browserForward(let target): try await browser.forward(target, origin: origin, agent: tool?.agentID)
        case .browserReload(let target): try await browser.reload(target, origin: origin, agent: tool?.agentID)
        case .browserFind(let params): return .browserFound(try await browser.find(params))
        case .browserSetHeld(let params): try await browser.setHeld(params)
        case .browserGeometry(let params): return .browserViewport(try await browser.geometry(params))
        case .browserInput(let params):
            // Exactly one form (#317): local `args` or a viewer's `remote`.
            guard params.args.isEmpty != (params.remote == nil) else {
                return .failure(ProtocolError(code: .invalidRequest, message: "browser.input needs either args or remote input"))
            }
            if let remote = params.remote {
                guard !isTool else { return .failure(ProtocolError(code: .invalidRequest, message: "Remote input is a viewer's")) }
                if let selection = try await browser.remoteInput(
                    params.tabID, remote, surface: params.surface, origin: origin, connection: connection
                ) {
                    return .browserSelection(selection)
                }
            } else {
                try await browser.input(params, origin: origin, connection: connection)
            }
        case .browserMediaAttach(let params):
            guard let connection, !isTool else { return .failure(Self.viewersOnly(request)) }
            return .browserMedia(try await browser.attachMedia(params, connection: connection))
        case .browserMediaDetach(let params):
            guard let connection, !isTool else { return .failure(Self.viewersOnly(request)) }
            try await browser.detachMedia(params, connection: connection)
        case .browserZoom(let params): try await browser.zoom(params)
        case .browserControl(let target): try await browser.control(target)
        case .browserViewerAttach(let params):
            guard let connection, !isRemote, !isTool else { return .failure(Self.localViewersOnly(request)) }
            try await browser.attachViewer(params, connection: connection)
        case .browserNativeAnswer(let params):
            guard let connection, !isRemote, !isTool else { return .failure(Self.localViewersOnly(request)) }
            try await browser.answerNative(params, connection: connection)
        case .browserCdp(let params): return .browserCdp(try await browser.cdp(params, agent: tool?.agentID))
        case .browserInspectorOpen(let target): try await browser.openInspector(target)
        case .browserInspectorClose(let target): try await browser.closeInspector(target)
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a browser tab request"))
        }
        return .accepted
    }

    /// `browser.*` requests (`route` hands over only those): open/update here, the live tab requests to
    /// `handleBrowserLive`. Remote connections reach here only under the tab's session topic (`browserRefusal`).
    private func handleBrowser(
        _ request: Request, tool: ToolScope?, unverified: Bool, connection: UUID?, isRemote: Bool
    ) async throws -> Response {
        let isTool = tool != nil
        if request.isBrowserSleep { return try await handleBrowserSleep(request, isTool: isTool, unverified: unverified) }
        if request.isBrowserNotes { return try await handleBrowserNotes(request, isTool: isTool, unverified: unverified) }
        switch request {
        case .browserOpen(var params):
            // `path` (ADR 0022): a local file opens as its `file://` page, for agents and the person on any client alike.
            if let path = params.path {
                params.url = try await browserFileURL(path: path, url: params.url, session: params.sessionID)
                params.path = nil
            }
            let tab = try await manager.openBrowser(params, openedBy: tool?.agentID)
            if isTool || unverified { await browser?.markAgentOpened(tab) }
            return .browserTab(tab)
        case .browserSetAppearance(let params):
            // Person-only (`ToolScope.admits`). Stored first; without a browser (tests) only the store changes.
            if let browser { try await browser.setAppearance(params) } else { try await manager.setBrowserAppearance(params) }
            return .accepted
        default:
            return try await handleBrowserLive(request, tool: tool, unverified: unverified, connection: connection, isRemote: isRemote)
        }
    }

    /// `browser.setKeepAwake|sleepPicture` (#1666): the person's (as `handleBrowserNotes`).
    private func handleBrowserSleep(_ request: Request, isTool: Bool, unverified: Bool) async throws -> Response {
        if isTool { return .failure(Self.personOnly(request)) }
        if unverified { return .failure(Self.personRequired(request)) }
        switch request {
        case .browserSetKeepAwake(let params):
            try await store.setBrowserKeepAwake(params)
            if params.keepAwake { await browser?.endBackground(params.tabID) }
            return .accepted
        case .browserSleepPicture(let target):
            guard let browser else { return .failure(BrowserService.unavailable) }
            return .browserSleepPicture(BrowserSleepPicture(data: try await browser.sleepPicture(target.tabID)))
        default: return .failure(Self.personOnly(request))
        }
    }

    /// `browser.notes.*` (#1644, ADR 0069): the person's notes on a page (the allowlist already denies a tool scope; this is
    /// the second line).
    private func handleBrowserNotes(_ request: Request, isTool: Bool, unverified: Bool) async throws -> Response {
        if isTool { return .failure(Self.personOnly(request)) }
        if unverified { return .failure(Self.personRequired(request)) }
        guard let browser, let browserNotes else { return .failure(BrowserService.unavailable) }
        switch request {
        case .browserNotesLookup(let params): return .browserNoteFound(try await browser.lookUpNoteElement(params))
        case .browserNotesList(let target): return .browserNotes(try await browserNotes.list(target.tabID))
        case .browserNotesAdd(let params): return .browserNote(try await browserNotes.add(params))
        case .browserNotesEdit(let params): try await browserNotes.edit(params)
        case .browserNotesRemove(let target): try await browserNotes.remove(target)
        case .browserNotesClear(let target): try await browserNotes.clear(target.tabID)
        case .browserNotesSetAgent(let params): try await browserNotes.setAgent(params)
        case .browserNotesSend(let params): try await browserNotes.send(params)
        default: return .failure(Self.personOnly(request))
        }
        return .accepted
    }

    /// `simulator.notes.*` (#1648), as `handleBrowserNotes`.
    private func handleSimulatorNotes(_ request: Request, isTool: Bool, unverified: Bool, connection: UUID?) async throws -> Response {
        if isTool { return .failure(Self.personOnly(request)) }
        if unverified { return .failure(Self.personRequired(request)) }
        guard let simulatorNotes else { return .failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")) }
        switch request {
        case .simulatorNotesList(let target): return .simulatorNotes(try await simulatorNotes.list(target))
        case .simulatorNotesAdd(let params):
            return .simulatorNote(try await simulatorNotes.add(params, connection: connection ?? SimulatorService.noConnection))
        case .simulatorNotesEdit(let params): try await simulatorNotes.edit(params)
        case .simulatorNotesRemove(let target): try await simulatorNotes.remove(target)
        case .simulatorNotesClear(let target): try await simulatorNotes.clear(target)
        case .simulatorNotesSetAgent(let params): try await simulatorNotes.setAgent(params)
        case .simulatorNotesSend(let params): try await simulatorNotes.send(params)
        default: return .failure(Self.personOnly(request))
        }
        return .accepted
    }

    /// `browserSites.*`: the person's clear. List/revoke/answer are 26.1 clients' site approval (#321, gone since
    /// #1240): answered as if nothing were saved or pending until the protocol floor passes them (ADR 0036). A tool scope
    /// never reaches them (the allowlist denies them first; this is the second line).
    private func handleBrowserSites(_ request: Request, isTool: Bool) async throws -> Response {
        guard !isTool else { return .failure(Self.personOnly(request)) }
        switch request {
        case .browserSitesList:
            return .browserSiteGrants(BrowserSiteGrantList(grants: [], persisted: true))
        case .browserSitesRevoke:
            return .accepted
        case .browserSitesAnswer:
            return .failure(ProtocolError(code: .notFound, message: "Approval is no longer pending"))
        case .browserSitesClear(let params):
            guard let browser else { return .failure(BrowserService.unavailable) }
            try await browser.clearSiteData(project: params.project, site: params.site)
            return .accepted
        default:
            return .failure(Self.personOnly(request))
        }
    }

    /// #321: the sites' stored data is the person's.
    static func personOnly(_ request: Request) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(request.method) is for the person")
    }

    /// `push.test` without a push sender (bare test handlers).
    static let pushUnavailable = ProtocolError(code: .invalidRequest, message: "This host doesn't send push notifications.")

    /// #520: what an unverified local caller may not do in the browser (ADR 0007).
    static func personRequired(_ request: Request) -> ProtocolError {
        ProtocolError(code: .personRequired, message: "\(request.method) can only come from the person, in Percolator")
    }

    /// #318: `browser.cdp` is for an agent's browser tools (a tool-scoped connection); every other connection is refused.
    static func agentToolsOnly(_ request: Request) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(request.method) is for agent browser tools")
    }

    /// #317: browser video is a viewer's (a tool scope or a connection-less caller has no screen).
    static func viewersOnly(_ request: Request) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(request.method) is for a viewer")
    }

    /// #344: native UI goes to a viewer on this Mac (a remote viewer would name files of another machine). Also refused for
    /// remote connections before any handler (`DaemonServer.browserRefusal`).
    static func localViewersOnly(_ request: Request) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(request.method) is for a viewer on this Mac")
    }

    /// `project.iconCandidates`: the project's images that could be its icon (`IconCandidateFinder`), on demand.
    /// Project-scoped, no trust, remote connections included.
    private func iconCandidates(_ params: ProjectIconCandidatesParams) async throws -> ProjectIconCandidates {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let name = project.name
        return ProjectIconCandidates(candidates: try await BlockingIO.run { IconCandidateFinder().find(root: root, names: [name]) })
    }

    /// `project.iconImage`: the bytes of the project's resolved icon image (`notFound` when it has none or it no longer
    /// validates), or with `path` of that repo-relative candidate (image rules; a `*.icon` bundle rendered to PNG).
    /// With `pixels` a PNG thumbnail of that side (`IconThumbnailCache`; the original when it can't do better).
    /// Project-scoped like the other project requests: no session topic is needed, remote connections included.
    private func iconImage(_ params: ProjectIconImageParams) async throws -> ProjectIconImage {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let thumbnails = IconThumbnailCache(root: manager.paths.iconCacheRoot)
        let (id, pixels) = (project.id, params.pixels)
        if let path = params.path {
            return try await BlockingIO.run {
                thumbnails.thumbnail(of: try IconImageStore().read(root: root, path: path), source: path, project: id, pixels: pixels)
            }
        }
        guard let resolved = project.settings?.resolvedIcon, case .image(let path, _) = resolved else {
            throw ProtocolError(code: .notFound, message: "\(project.name) has no icon image")
        }
        return try await BlockingIO.run {
            thumbnails.thumbnail(of: try IconImageStore().read(root: root, resolved: resolved), source: path, project: id, pixels: pixels)
        }
    }

    /// `project.importIcon`: stores the image in the repo (`.percolator/icon.<ext>`, or `icon.local.<ext>` beside a
    /// tracked or Shared icon, which is never replaced); settings are not changed. With `sourcePath` the repo's Icon
    /// Composer bundle is rendered to PNG and stored the same way (`data`/`ext` ignored).
    private func importIcon(_ params: ImportProjectIconParams) async throws -> ImportProjectIconResult {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let keeping = await IconImageStore.protectedNames(
            root: root, isGitRepository: project.isGitRepository, shared: project.settings?[.icon].shared)
        let path: String
        if let sourcePath = params.sourcePath {
            path = try await BlockingIO.run { try IconImageStore().importBundle(root: root, sourcePath: sourcePath, keeping: keeping) }
        } else {
            let (data, ext) = (params.data, params.ext)
            path = try await BlockingIO.run { try IconImageStore().importImage(root: root, data: data, ext: ext, keeping: keeping) }
        }
        return ImportProjectIconResult(path: path)
    }

    private func handleDisk(_ request: Request) async throws -> Response {
        switch request {
        case .diskUsage(let params): .diskUsage(try await manager.diskUsage(params))
        case .diskSkipped(let params): .diskSkipped(try await manager.diskSkipped(params))
        case .diskReclaim(let params): .diskReclaim(try await manager.diskReclaim(params))
        default: .failure(ProtocolError(code: .invalidRequest, message: "Not a disk request"))
        }
    }

    /// The host's folders for Add Project (#208, #1725, #1727).
    private func handleHostFolders(_ request: Request) async throws -> Response {
        switch request {
        case .hostBrowse(let params): .hostDirectory(try await browseHost(params))
        case .hostCheckDestination(let params): .hostDestination(try await checkDestination(params))
        case .hostRepositories(let params): .hostRepositories(try await findRepositories(params))
        case .hostUsedRepositories(let params): .hostUsedRepositories(try await findUsedRepositories(params))
        default: .failure(ProtocolError(code: .invalidRequest, message: "Not a folder request"))
        }
    }

    /// `host.browse` within its deadline; a privacy denial or timeout on a protected location says macOS needs permission.
    private func browseHost(_ params: HostBrowseParams) async throws -> HostDirectory {
        let snapshot = await store.snapshot
        let recent = HostBrowser.recentProjectPath(
            projects: snapshot.projects, sessions: snapshot.sessions, space: params.space, layout: snapshot.sidebar)
        let browser = HostBrowser(home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        let projects = snapshot.projects
        do {
            return try await Deadline.run(seconds: HostBrowser.timeoutSeconds, timeoutMessage: HostBrowser.timeoutMessage) {
                var browser = browser
                browser.syncedHomeFolders = FolderRisks.syncedHomeFolders()
                return try browser.browse(path: params.path, projects: projects, recentProjectPath: recent)
            }
        } catch {
            throw browser.explaining(error, path: params.path, recentProjectPath: recent)
        }
    }

    /// `host.checkDestination` within `host.browse`'s deadline and with its privacy wording.
    private func checkDestination(_ params: HostDestinationParams) async throws -> HostDestination {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        do {
            return try await Deadline.run(seconds: HostBrowser.timeoutSeconds, timeoutMessage: HostBrowser.timeoutMessage) {
                try ProjectDestination(home: home, syncedHomeFolders: FolderRisks.syncedHomeFolders())
                    .check(parent: params.parent, name: params.name, opened: params.opened)
            }
        } catch {
            throw HostBrowser(home: home).explaining(error, path: params.parent, recentProjectPath: nil)
        }
    }

    /// `host.repositories` within `host.browse`'s deadline and with its privacy wording.
    private func findRepositories(_ params: HostRepositoriesParams) async throws -> HostRepositories {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let projects = await store.projects
        do {
            return try await Deadline.run(seconds: HostBrowser.timeoutSeconds, timeoutMessage: HostBrowser.timeoutMessage) {
                try HostRepositoryFinder(home: home).find(in: params.path, opened: params.opened, projects: projects)
            }
        } catch {
            throw HostBrowser(home: home).explaining(error, path: params.path, recentProjectPath: nil)
        }
    }

    /// `host.usedRepositories` (#1728). Full Disk Access means no folder prompts, so none waits for the person.
    private func findUsedRepositories(_ params: HostUsedRepositoriesParams) async throws -> HostUsedRepositories {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), fullDiskAccess = fullDiskAccess
        let projects = await store.projects, conversations = await storedConversations()
        do {
            return try await Deadline.run(seconds: UsedRepositoryFinder.timeoutSeconds, timeoutMessage: UsedRepositoryFinder.timeoutMessage) {
                UsedRepositoryFinder(
                    home: home, syncedHomeFolders: FolderRisks.syncedHomeFolders(), includesGuarded: params.includesGuarded || fullDiskAccess?.check() == true
                ).find(reading: conversations, projects: projects)
            }
        } catch {
            throw UsedRepositoryFinder.explaining(error, includesGuarded: params.includesGuarded)
        }
    }

    /// Pairing, devices, remote status/configuration and invitations: answered by `RemoteService`.
    private func handleRemote(_ request: Request) async -> Response {
        if let remote, let response = await remote.handle(request) { return response }
        if case .remoteStatus = request { return .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0, invitationOnly: false)) }
        return .failure(ProtocolError(code: .invalidRequest, message: "remote access is not available"))
    }

    /// `host.setSetting`; a provider's binary path re-checks the providers (#457).
    private func setHostSetting(_ params: HostSettingParams) async throws -> Response {
        guard let hostSettings else { return .failure(ProtocolError(code: .invalidRequest, message: "Host settings aren't available")) }
        try await hostSettings.set(params)
        if HostSettingsService.isBinaryPathKey(params.key) { await agents.refreshProviders() }
        if HostSettingsService.isModelKey(params.key) { await agents.reconcileRefusedModels() }
        return .accepted
    }

    /// `host.checkAccess`: probes again and stores the answer (`host.access` on change).
    private func checkFullDiskAccess() async -> Response {
        guard let fullDiskAccess else {
            return .failure(ProtocolError(code: .invalidRequest, message: "This daemon doesn't report Full Disk Access"))
        }
        let value = fullDiskAccess.check()
        await store.setFullDiskAccess(value)
        return .hostAccess(HostAccess(fullDiskAccess: value))
    }

    private func handleVMImage(_ request: Request) async throws -> Response {
        guard let vmImages else {
            return .failure(ProtocolError(code: .invalidRequest, message: "VM images aren't available"))
        }
        switch request {
        case .vmImageStatus: return .vmImage(await vmImages.status())
        case .vmImageSetup(let params): return .vmImage(try await vmImages.setUp(params))
        case .vmImageCancel: return .vmImage(await vmImages.cancel())
        case .vmImageDelete(let params): return .vmImage(try await vmImages.delete(build: params.build))
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is not a VM image request"))
        }
    }

    /// `daemon.shutdown`. DaemonServer refuses it on a remote connection before it gets here.
    /// `daemon.shutdown` and `daemon.cancelDrain` (#494). DaemonServer refuses both on a remote connection.
    private func daemonLifecycle(_ request: Request) async -> Response {
        switch request {
        case .daemonShutdown(let params): return await requestShutdown(params)
        case .daemonCancelDrain:
            await drainer.cancel()
            return .accepted
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is not a daemon request"))
        }
    }

    /// With `whenIdle`, a drain (#494) that stops the daemon once its agents are idle; otherwise a stop now, which also
    /// ends a drain under way (its held queues load running after a restart).
    private func requestShutdown(_ params: DaemonShutdownParams) async -> Response {
        let restart = params.restarts
        guard let shutdown, shutdown.isHandled else {
            return .failure(ProtocolError(code: .invalidRequest, message: "This daemon can't be stopped by request"))
        }
        if params.waitsForIdle {
            // Nil only when a stop is already under way: nothing left to wait for.
            await drainer.begin(restart ? .restart : .quit, holds: params.holdsNewWork)
            return .accepted
        }
        await drainer.takeOver()
        // The stop itself begins once the notice is published, after the coordinator's grace.
        _ = await shutdown.stop(restart: restart, store: store)
        return .accepted
    }

    private func handleSlots(_ request: Request) async throws -> Response {
        guard let slots else { return .failure(ProtocolError(code: .invalidRequest, message: "Slots aren't available")) }
        switch request {
        case .slotsPrioritize(let params): try await slots.prioritize(params)
        case .slotsCancel(let params): try await slots.cancel(params)
        case .slotsTimelines: return .slotTimelines(try await slots.timelines())
        default: return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't a slots request"))
        }
        return .accepted
    }

    /// Paired remote devices included: the host answers with its own `gh` login.
    private func linkPreview(_ url: String) async throws -> LinkPreview {
        guard let linkPreviews else { throw ProtocolError(code: .previewUnavailable, message: "link previews unavailable") }
        return try await linkPreviews.preview(url)
    }

    private func handle(_ request: Request, accounts: AccountService, connection: UUID?, isRemote: Bool) async throws -> Response {
        switch request {
        case .accountList:
            return .accounts(await accounts.list())
        case .accountCreate(let params):
            return .account(try await accounts.create(label: params.label, provider: params.provider))
        case .accountRename(let params):
            return .account(try await accounts.rename(params.accountID, label: params.label))
        case .accountRemove(let params):
            try await accounts.remove(params.accountID, force: params.force)
            return .accepted
        case .accountRefresh(let target):
            return .account(try await accounts.refresh(target.accountID))
        case .accountLogin(let params):
            return .accountLoginURL(try await accounts.login(params.accountID, isNewAccount: params.isNewAccount, connection: connection, loopback: !isRemote))
        case .accountLoginSubmitCode(let params):
            try await accounts.submitLoginCode(params.accountID, code: params.code)
            return .accepted
        case .accountLoginCancel(let target):
            await accounts.cancelLogin(target.accountID)
            return .accepted
        case .accountSetDefault(let params):
            return .defaultAccount(try await accounts.setDefault(params))
        case .usageRefresh(let target):
            await accounts.refreshUsage(target.accountID)
            return .accepted
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't an account request"))
        }
    }
}
