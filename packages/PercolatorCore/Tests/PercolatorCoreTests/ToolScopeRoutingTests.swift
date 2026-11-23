import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `RequestHandler` with a `ToolScope`: an allowlist, everything else denied.
@Suite(.timeLimit(.minutes(1))) struct ToolScopeRoutingTests {
    private struct SetupFailed: Error {}

    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let mine: Session
        let other: Session
        let scope: ToolScope
    }

    static func rig() async throws -> Rig {
        let f = try await ManagerFixture.make()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let mine = try await f.rootSession(named: "mine")
        let other = try await f.rootSession(named: "other")
        let agent = try #require(mine.agents.first?.id)
        return Rig(f: f, handler: handler, mine: mine, other: other, scope: ToolScope(sessionID: mine.id, agentID: agent))
    }

    func scoped(_ rig: Rig, _ request: Request) async -> Response {
        await rig.handler.handle(request, connection: UUID(), isRemote: false, scope: rig.scope)
    }

    func expectDenied(_ response: Response, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .failure(let error) = response else {
            Issue.record("expected denial, got \(response) \(comment.map { "\($0)" } ?? "")", sourceLocation: sourceLocation)
            return
        }
        #expect(error.message.contains("not allowed for this tool"), "\(error.message) \(comment.map { "\($0)" } ?? "")", sourceLocation: sourceLocation)
    }

    func openTab(_ rig: Rig, in session: Session) async throws -> BrowserTabID {
        guard case .browserTab(let id) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: "http://localhost:1/"))) else {
            throw SetupFailed()
        }
        return id
    }

    @Test func browserOpenForItsOwnSessionIsAllowed() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let response = await scoped(rig, .browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:5173/")))
        guard case .browserTab(let id) = response else { Issue.record("expected browserTab, got \(response)"); return }
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.map(\.id) == [id])
    }

    @Test func browserOpenForAnotherSessionIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        expectDenied(await scoped(rig, .browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "http://localhost:5173/"))))
        #expect(await rig.f.store.session(rig.other.id)?.browserTabs == nil)
    }

    /// The read loop's `browser.` arm keys on `browserTarget` (#319): every `browser.*` request must name one, and no
    /// other request may.
    @Test func everyBrowserRequestNamesItsTarget() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let samples = Self.samples(rig)
        let browser = samples.filter { $0.method.hasPrefix("browser.") }
        #expect(browser.count == 19)
        for request in browser { #expect(request.browserTarget != nil, "\(request.method)") }
        for request in samples where !request.method.hasPrefix("browser.") { #expect(request.browserTarget == nil, "\(request.method)") }
    }

    /// #319/#318: a tool may navigate/back/forward/reload/cdp a tab its own session holds now; geometry, input, zoom, control
    /// and setAppearance are the person's. No browser service in this rig: allowed ones fail as unavailable, not as denied.
    @Test func ownTabHistoryRequestsPassTheScopeTheRestAreDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let tab = try await openTab(rig, in: rig.mine)
        let allowed: Set<String> = ["browser.navigate", "browser.back", "browser.forward", "browser.reload", "browser.cdp"]
        for request in Self.browserTabSamples(tab) {
            let response = await scoped(rig, request)
            if allowed.contains(request.method) {
                guard case .failure(let error) = response else { Issue.record("\(request.method): \(response)"); continue }
                #expect(error.code == .browserUnavailable, "\(request.method)")
            } else {
                expectDenied(response, "\(request.method)")
            }
        }
    }

    @Test func anotherSessionsOrAnUnknownTabIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let theirs = try await openTab(rig, in: rig.other)
        for tab in [theirs, BrowserTabID(host: ManagerFixture.host, local: "ghost")] {
            for request in Self.browserTabSamples(tab) { expectDenied(await scoped(rig, request), "\(request.method)") }
        }
    }

    @Test func closingItsOwnBrowserTabsIsAllowed() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let first = try await openTab(rig, in: rig.mine)
        let second = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:2/")))
        guard case .browserTab(let secondID) = second else { throw SetupFailed() }
        let response = await scoped(rig, .layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(first)), .closeTab(.browser(secondID))])))
        guard case .session(let updated) = response else { Issue.record("expected session, got \(response)"); return }
        #expect(updated.browserTabs == nil)
    }

    /// The browser half of the workspace rules (#67, `ToolWorkspaceRoutingTests` has the rest): a tab of another session
    /// is never the tool's, a batch with one denied op is denied whole.
    @Test func layoutApplyOnBrowserTabsOutsideItsSessionIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let mineTab = try await openTab(rig, in: rig.mine)
        let otherTab = try await openTab(rig, in: rig.other)
        let terminal = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: rig.mine.id, preset: nil, cols: 80, rows: 24))
        let before = await rig.f.store.snapshot
        let denied: [(String, LayoutApplyParams)] = [
            ("other session's tab in own session", LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(otherTab))])),
            ("other session's tab in its session", LayoutApplyParams(sessionID: rig.other.id, ops: [.closeTab(.browser(otherTab))])),
            ("own tab named under the other session", LayoutApplyParams(sessionID: rig.other.id, ops: [.closeTab(.browser(mineTab))])),
            ("other session's tab moved", LayoutApplyParams(sessionID: rig.mine.id, ops: [.moveTab(.browser(otherTab), to: .main, at: nil)])),
            ("other session's tab opened", LayoutApplyParams(sessionID: rig.mine.id, ops: [.openTab(.browser(otherTab), in: .main, at: nil)])),
            ("terminal surface", LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.terminal(terminal.id))])),
            ("mixed close", LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(mineTab)), .closeTab(.terminal(terminal.id))])),
            ("no ops", LayoutApplyParams(sessionID: rig.mine.id, ops: [])),
        ]
        for (name, params) in denied {
            expectDenied(await scoped(rig, .layoutApply(params)), "\(name)")
        }
        #expect(await rig.f.store.snapshot == before)
    }

    /// #323: the new `browser.input` shapes and the geometry origin stay denied to tools; viewer events never admitted.
    @Test func textFocusAndOriginGeometryAreDeniedAndViewerEventsNotAdmitted() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let tab = try await openTab(rig, in: rig.mine)
        expectDenied(await scoped(rig, .browserInput(BrowserInputParams(tabID: tab, args: ["type": "focus", "on": "true"]))))
        expectDenied(await scoped(rig, .browserInput(BrowserInputParams(tabID: tab, args: ["type": "text", "calls": "[]"]))))
        let magnify = BrowserHostInput.magnify(try .init(x: 1, y: 2, magnification: 0.1, phase: .change)).args()
        expectDenied(await scoped(rig, .browserInput(BrowserInputParams(tabID: tab, args: magnify))))
        expectDenied(await scoped(rig, .browserGeometry(BrowserGeometryParams(tabID: tab, w: 8, h: 6, x: 1, y: 2, below: 3))))
        #expect(!rig.scope.admits(.browserViewer(BrowserViewerEvent(sessionID: rig.mine.id, tabID: tab, kind: .cursor(1)))))
    }

    /// #317: browser video and remote viewer input are a viewer's: denied to tools on their own session's tab too.
    @Test func browserMediaAndRemoteInputAreDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let tab = try await openTab(rig, in: rig.mine)
        expectDenied(await scoped(rig, .browserMediaAttach(BrowserMediaAttachParams(tabID: tab, maxPixels: 4096, maxFps: 30, codecs: [.h264]))))
        expectDenied(await scoped(rig, .browserMediaDetach(BrowserMediaDetachParams(tabID: tab))))
        for remote: BrowserRemoteInput in [.copy, .cut, .text("a"), .mouse(.init(type: .move, button: .none, x: 0, y: 0, clicks: 0, modifiers: 0))] {
            expectDenied(await scoped(rig, .browserInput(BrowserInputParams(tabID: tab, remote: remote))))
        }
    }

    @Test func readsOfItsOwnSessionPassTheScopeAndOtherSessionsDont() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        // No files/diff service in this rig: an allowed read reaches the handler and fails as unavailable, not as denied.
        for request: Request in [
            .filesList(FilePathParams(sessionID: rig.mine.id, path: "")), .filesRead(FilePathParams(sessionID: rig.mine.id, path: "a")),
            .filesSearch(FileSearchParams(sessionID: rig.mine.id, query: "a")), .diffFile(DiffFileParams(sessionID: rig.mine.id, path: "a")),
        ] {
            guard case .failure(let error) = await scoped(rig, request) else { continue }
            #expect(!error.message.contains("not allowed for this tool"), "\(request.method)")
        }
        for request: Request in [
            .filesList(FilePathParams(sessionID: rig.other.id, path: "")), .filesRead(FilePathParams(sessionID: rig.other.id, path: "a")),
            .filesSearch(FileSearchParams(sessionID: rig.other.id, query: "a")), .diffFile(DiffFileParams(sessionID: rig.other.id, path: "a")),
        ] {
            expectDenied(await scoped(rig, request), "\(request.method)")
        }
    }

    /// One sample of every `Request` kind, each aimed at the scoped session where it names one but never in an allowed
    /// shape: every one must be denied and change nothing. A new `Request` case breaks `Self.kind(of:)` (exhaustive),
    /// forcing a sample here, so a new request kind is default-denied for scoped connections unless allowed on purpose.
    @Test func everyOtherRequestKindIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let samples = Self.samples(rig)
        #expect(Set(samples.map(Self.kind(of:))) == Set(0..<Self.kindCount))
        let before = await rig.f.store.snapshot
        for request in samples {
            expectDenied(await scoped(rig, request), "\(request.method)")
        }
        #expect(await rig.f.store.snapshot == before)
    }

    /// The read loop's topic gate keys on `simulatorSessionID`: every `simulator.*` request must name a session, or a new
    /// kind added to `Request` but not to that switch would skip the gate.
    @Test func everySimulatorRequestNamesItsSession() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let simulatorSamples = Self.simulatorSamples(rig.mine.id, agent: nil)
        #expect(simulatorSamples.count == 22)
        // Every simulator kind of `samples` is among them (none missed).
        let kinds = Set(Self.samples(rig).filter { $0.method.hasPrefix("simulator.") }.map(Self.kind(of:)))
        #expect(kinds == Set(simulatorSamples.map(Self.kind(of:))))
        for request in simulatorSamples {
            #expect(request.simulatorSessionID == rig.mine.id, "\(request.method)")
        }
    }

    /// The agent simulator tools (#291): the allowed kinds of its own session pass the scope (this rig has no simulator
    /// service, so they fail as unavailable, or `openTab` opens a tab); the others are denied even for its own session.
    @Test func ownSessionSimulatorRequestsPassTheScopeOnlyForAllowedKinds() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let samples = Self.simulatorSamples(rig.mine.id, agent: nil)
        #expect(Set(samples.map(\.method)).isSuperset(of: Self.allowedSimulatorMethods))
        for request in samples {
            let response = await scoped(rig, request)
            if Self.allowedSimulatorMethods.contains(request.method) {
                if case .failure(let error) = response {
                    #expect(!error.message.contains("not allowed for this tool"), "\(request.method)")
                }
            } else {
                expectDenied(response, "\(request.method)")
            }
        }
        #expect(await rig.f.store.session(rig.mine.id)?.simulatorTabs?.count == 1)
    }

    @Test func simulatorRequestsForAnotherSessionAreDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let before = await rig.f.store.snapshot
        for request in Self.simulatorSamples(rig.other.id, agent: nil) {
            expectDenied(await scoped(rig, request), "\(request.method)")
        }
        #expect(await rig.f.store.snapshot == before)
    }

    /// Tool connections skip the read loop's `simulatorRefusal`, so the allowlist itself checks a screenshot's `attachTo`:
    /// only an agent of the scope's session.
    @Test func aScreenshotAttachedToAnAgentOutsideItsSessionIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        func screenshot(_ agent: AgentID) -> Request {
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.mine.id, udid: "UDID", attachTo: agent))
        }
        let own = await scoped(rig, screenshot(rig.scope.agentID))
        guard case .failure(let error) = own else { Issue.record("expected unavailable, got \(own)"); return }
        #expect(error.code == .simulatorUnavailable)
        let foreign = try #require(rig.other.agents.first?.id)
        expectDenied(await scoped(rig, screenshot(foreign)), "other session's agent")
        expectDenied(await scoped(rig, screenshot(AgentID(host: ManagerFixture.host, local: "nobody"))), "unknown agent")
        // Named under the other session with its own agent: still the wrong session.
        let elsewhere = Request.simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.other.id, udid: "UDID", attachTo: foreign))
        expectDenied(await scoped(rig, elsewhere), "other session")
    }

    /// `host.setSetting` is host-level, never a scoped (tool) request: denied before anything is written.
    @Test func hostSetSettingIsHostLevelAndDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let request = Request.hostSetSetting(HostSettingParams(key: HostSettingKey.autoNameEnabled, value: .bool(false)))
        expectDenied(await scoped(rig, request), "\(request.method)")
        #expect(request.simulatorSessionID == nil)
    }

    @Test func requestsWithoutAScopeAreRoutedAsBefore() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let response = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "")), connection: UUID(), isRemote: false, scope: nil)
        guard case .browserTab = response else { Issue.record("expected browserTab, got \(response)"); return }
    }

    @Test func aHandlerThatDoesNotKnowScopesRefusesScopedRequests() async {
        let response = await ConnectionRecorder().handle(.accountList, connection: UUID(), isRemote: false, scope: ToolTokenRegistryTests.scope("s", "a"))
        expectDenied(response)
    }

    static func samples(_ rig: Rig) -> [Request] {
        let host = ManagerFixture.host
        let session = rig.mine.id
        let project = rig.mine.projectID
        let agent = rig.scope.agentID
        let terminal = TerminalID(host: host, local: "t")
        let target = AgentTarget(agentID: agent)
        let terminalTarget = TerminalTarget(terminalID: terminal)
        return [
            .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, token: "x")),
            .projectAdd(ProjectAddParams(path: rig.f.repo.path)),
            .hostBrowse(HostBrowseParams(path: "/")),
            .projectTrust(ProjectTarget(projectID: project)),
            .projectSetTrust(SetTrustParams(projectID: project, hash: nil)),
            .projectTrustFile(TrustFileParams(projectID: project, file: ".mcp.json")),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project, key: .tint, user: .remove)),
            .projectBranches(ProjectBranchesParams(projectID: project)),
            .projectIconImage(ProjectIconImageParams(projectID: project)),
            .projectImportIcon(ImportProjectIconParams(projectID: project, data: Data(), ext: "png")),
            .projectIconCandidates(ProjectIconCandidatesParams(projectID: project)),
            .projectEmptyWorktreePool(ProjectTarget(projectID: project)),
            .diskUsage(DiskUsageParams(projectID: project)),
            .diskReclaim(DiskReclaimParams(projectID: project, dryRun: true)),
            .linkPreview(LinkPreviewParams(url: "https://example.com")),
            .projectRename(ProjectRenameParams(projectID: project, name: "n")),
            .projectRemove(ProjectRemoveParams(projectID: project, removeWorktrees: false, force: true)),
            .sidebarApply(SidebarApplyParams(ops: [.setProjectSort(.alphabetical)])),
            .sessionCreate(SessionCreateParams(projectID: project, name: "n", workspace: .root)),
            .sessionFork(SessionForkParams(sessionID: session, agentID: agent, messageID: "msg_1", workspace: .same, name: "n")),
            .sessionPreviewWorkspace(SessionPreviewParams(projectID: project, name: "n", workspace: nil)),
            .sessionArchive(SessionArchiveParams(sessionID: session, removeWorktree: false, force: true)),
            .sessionUnarchive(SessionTarget(sessionID: session)),
            .sessionRename(SessionRenameParams(sessionID: rig.other.id, name: "renamed", branch: nil)),
            // Allowed only for the caller's own session (`SessionReportToolTests`): another's is denied.
            .sessionReport(SessionReportParams(sessionID: rig.other.id, state: .done, summary: "x")),
            // Allowed only from the caller's own session (`SessionCreateToolTests`): another's is denied.
            .sessionSpawn(SessionSpawnParams(sessionID: rig.other.id, prompt: "x")),
            // The person's (#699): a tool never answers a spawn approval or clears a budget.
            .spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: "r", answer: .allowOnce)),
            .sessionRevokeSpawnBudget(SessionTarget(sessionID: session)),
            // The person's (#704): a tool never detaches a child from its parent.
            .sessionDetach(SessionTarget(sessionID: session)),
            // Allowed only for the caller's own attached children (`SessionChildControlTests`): not a session that isn't one.
            .sessionStop(SessionTarget(sessionID: rig.other.id)),
            // Allowed only from the caller's own session (`SessionMessageToolTests`): another's is denied.
            .sessionList(SessionListParams(sessionID: rig.other.id)),
            .sessionSend(SessionSendParams(sessionID: rig.other.id, to: session, text: "x")),
            // The person's (#701): a tool never releases or drops a held message.
            .heldMessageAnswer(HeldMessageAnswerParams(messageID: "m", release: true)),
            .layoutApply(LayoutApplyParams(sessionID: session, op: .closeTab(.agent(agent)))),
            .layoutReveal(LayoutRevealParams(sessionID: rig.other.id, surface: .diff)),
            .sessionMarkSeen(SessionTarget(sessionID: session)),
            .sessionVisible(SessionVisibleParams(sessionIDs: [session])),
            .usageRefresh(AccountTarget(accountID: Account.defaultID)),
            .slashCommandUsed(SlashCommandUsedParams(provider: .claude, name: "review")),
            .browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "")),
            .agentPrompt(AgentPromptParams(agentID: agent, text: "hi")),
            .agentInterrupt(target),
            .agentRespond(AgentRespondParams(agentID: agent, requestID: "r", decision: .allow)),
            .agentSubscribe(target),
            .agentUnsubscribe(target),
            .agentHistory(AgentHistoryParams(agentID: agent, before: 0, limit: nil)),
            .agentOpenInTerminal(OpenInTerminalParams(agentID: agent, interrupt: false, cols: 80, rows: 24)),
            .agentReturnToRendered(target),
            .agentClear(target),
            .agentSetProvider(AgentSetProviderParams(agentID: agent, provider: .codex)),
            // Allowed only for the caller's own agent (`agentCompactIsAllowedForTheCallersOwnAgentOnly`): another's is denied.
            .agentCompact(AgentCompactParams(agentID: rig.other.agents[0].id)),
            .agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: "q")),
            .agentQueueCancel(QueuedPromptTarget(agentID: agent, id: "q")),
            .agentQueueTake(QueuedPromptTarget(agentID: agent, id: "q")),
            .taskOutput(TaskOutputParams(agentID: agent, taskID: "t", offset: nil)),
            .taskStop(TaskStopParams(agentID: agent, taskID: "t")),
            .terminalOpen(TerminalOpenParams(sessionID: rig.other.id, preset: nil, cols: 80, rows: 24)),
            .terminalClose(terminalTarget),
            .terminalRestart(TerminalRestartParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalResize(TerminalResizeParams(terminalID: terminal, cols: 80, rows: 24)),
            .terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 1)),
            .terminalUnsubscribe(terminalTarget),
            .diffSubscribe(SessionTarget(sessionID: session)),
            .diffUnsubscribe(SessionTarget(sessionID: session)),
            .diffFile(DiffFileParams(sessionID: rig.other.id, path: "a")),
            .filesList(FilePathParams(sessionID: rig.other.id, path: "")),
            .filesRead(FilePathParams(sessionID: rig.other.id, path: "a")),
            .filesSearch(FileSearchParams(sessionID: rig.other.id, query: "a")),
            .filesSubscribe(SessionTarget(sessionID: session)),
            .filesUnsubscribe(SessionTarget(sessionID: session)),
            // A preview's chunks and follows are the person's: even in its own session a tool reads with `files.read`.
            .filesReadRange(FileRangeParams(sessionID: rig.mine.id, path: "a", offset: 0, length: 1)),
            .filesWatch(FilePathParams(sessionID: rig.mine.id, path: "a")),
            .filesUnwatch(FilePathParams(sessionID: rig.mine.id, path: "a")),
            // #475: allowed in its own session only (`PreviewTabRequestTests`).
            .previewOpen(PreviewOpenParams(sessionID: rig.other.id, path: "a")),
            .accountList,
            .accountCreate(AccountCreateParams(label: "l")),
            .accountRename(AccountRenameParams(accountID: "a", label: "l")),
            .accountRemove(AccountRemoveParams(accountID: "a", force: true)),
            .accountRefresh(AccountTarget(accountID: "a")),
            .accountLogin(AccountLoginParams(accountID: "a", isNewAccount: false)),
            .accountLoginSubmitCode(AccountLoginCodeParams(accountID: "a", code: "c")),
            .accountLoginCancel(AccountTarget(accountID: "a")),
            .sessionSetAccount(SetAccountParams(sessionID: session, accountID: nil)),
            .projectSetDefaultAccount(SetProjectAccountParams(projectID: project, accountID: nil)),
            .projectSetDefault(SetProjectDefaultParams(projectID: project)),
            .accountSetDefault(SetDefaultAccountParams(accountID: nil)),
            .agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings())),
            .pairingApprove(id: "p"),
            .pairingDeny(id: "p"),
            .deviceList,
            .deviceRevoke(id: "d-00000000"),
            .remoteStatus,
            .remoteConfigure(RemoteConfigureParams(enabled: true)),
            .remoteInterfaces,
            .invitationCreate,
            .invitationCancel(id: "i"),
            .daemonShutdown(DaemonShutdownParams(restart: false)),
            .daemonCancelDrain,
            .hostCheckAccess,
            .providersCheck,
            .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false))),
            .slotsSubscribe,
            .slotsUnsubscribe,
            .slotsPrioritize(SlotPrioritizeParams(sessionID: session, minutes: 30)),
            .slotsCancel(SlotCancelParams(jobID: "build:1")),
            .slotsFollow(SlotFollowParams(jobID: "build:1")),
            .slotsUnfollow(SlotFollowParams(jobID: "build:1")),
            .slotsTimelines,
            .sub(.session(session)),
            .unsub(.session(session)),
            .attachmentBegin(AttachmentBeginParams(agentID: agent, name: "a", mimeType: "text/plain", size: 0)),
            .attachmentFinish(AttachmentUploadTarget(uploadID: 1)),
            .attachmentCancel(AttachmentUploadTarget(uploadID: 1)),
            .attachmentRead(AttachmentReadParams(agentID: agent, id: AttachmentID(hashing: Data()))),
            .attachmentDerive(AttachmentDeriveParams(agentID: agent, id: AttachmentID(hashing: Data()), imageSize: .small)),
            .attachmentMovePending(AttachmentMovePendingParams(agentID: agent, fromProjectID: project, toProjectID: project)),
            .attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: project, agentID: agent)),
            .portsSubscribe(SessionTarget(sessionID: session)),
            .portsUnsubscribe(SessionTarget(sessionID: session)),
            .notificationsSubscribe(NotificationsSubscribeParams(kinds: [.waiting])),
        ] + simulatorSamples(rig.other.id, agent: nil) + browserTabSamples(BrowserTabID(host: host, local: "b")) + browserSitesSamples
    }

    /// Every `simulator.*` request kind once, naming `session` (`attachTo` = `agent`).
    static func simulatorSamples(_ session: SessionID, agent: AgentID?) -> [Request] {
        let device = SimulatorDeviceParams(sessionID: session, udid: "UDID")
        return [
            .simulatorList(SessionTarget(sessionID: session)),
            .simulatorBoot(device),
            .simulatorShutdown(device),
            .simulatorAttach(device),
            .simulatorDetach(device),
            .simulatorControl(SimulatorControlParams(sessionID: session, udid: "UDID", setting: .appearance, value: "dark")),
            .simulatorInput(SimulatorInputParams(sessionID: session, udid: "UDID", seq: 1, events: [])),
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session, udid: "UDID", attachTo: agent)),
            .simulatorSubscribe(SessionTarget(sessionID: session)),
            .simulatorUnsubscribe(SessionTarget(sessionID: session)),
            .simulatorRecover(device),
            .simulatorButton(SimulatorButtonParams(sessionID: session, udid: "UDID", button: .home)),
            .simulatorRotate(device),
            .simulatorErase(device),
            .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session)),
            .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session, tabID: SimulatorTabID(host: session.host, local: "t"), udid: "UDID")),
            .simulatorUITree(device),
            .simulatorApp(SimulatorAppParams(sessionID: session, udid: "UDID", action: .launch, value: "com.apple.Preferences")),
            .simulatorText(SimulatorTextParams(sessionID: session, udid: "UDID", text: "hi")),
            .simulatorFold(SimulatorFoldParams(sessionID: session, udid: "UDID", angle: 90)),
            .simulatorFrameImage(SimulatorFrameImageParams(sessionID: session, udid: "UDID", frameID: "f")),
            .simulatorScreenshotRead(SimulatorScreenshotReadParams(sessionID: session, udid: "UDID", id: "a", offset: 0, length: 1)),
        ]
    }

    /// The `simulator.*` kinds a tool may send for its own session (spec #291); the rest stay denied.
    static let allowedSimulatorMethods: Set<String> = [
        "simulator.list", "simulator.boot", "simulator.shutdown", "simulator.attach", "simulator.detach", "simulator.input",
        "simulator.button", "simulator.control", "simulator.screenshot", "simulator.uiTree", "simulator.app", "simulator.text",
        "simulator.fold", "simulator.openTab", "simulator.frameImage",
    ]

    static let kindCount = 163

    /// Every `browser.*` tab request once (#319), on `tab`.
    static func browserTabSamples(_ tab: BrowserTabID) -> [Request] {
        let target = BrowserTabTarget(tabID: tab)
        return [
            .browserNavigate(BrowserNavigateParams(tabID: tab, url: "http://localhost:1/")), .browserBack(target), .browserForward(target),
            .browserReload(target), .browserGeometry(BrowserGeometryParams(tabID: tab, w: 800, h: 600)),
            .browserInput(BrowserInputParams(tabID: tab, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"])),
            .browserZoom(BrowserZoomParams(tabID: tab, level: 1)), .browserControl(target),
            .browserViewerAttach(BrowserViewerAttachParams(tabID: tab, attached: true)),
            .browserNativeAnswer(BrowserNativeAnswerParams(tabID: tab, id: 1, answer: .index(-1))),
            .browserMediaAttach(BrowserMediaAttachParams(tabID: tab, maxPixels: 4096, maxFps: 30, codecs: [.h264])),
            .browserMediaDetach(BrowserMediaDetachParams(tabID: tab)),
            .browserCdp(BrowserCdpParams(tabID: tab, method: "Runtime.evaluate", params: .object(["expression": .string("1")]))),
            .browserSetAppearance(BrowserSetAppearanceParams(tabID: tab, appearance: .dark)),
            // #416: the inspector and its surface are the person's.
            .browserInspectorOpen(target), .browserInspectorClose(target),
            .browserGeometry(BrowserGeometryParams(tabID: tab, w: 800, h: 600, surface: .inspector)),
            .browserInput(BrowserInputParams(tabID: tab, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"], surface: .inspector)),
        ]
    }

    /// `browserSites.*` (#321) and `person.approval.answer` (#488): the person's, name no tab or session, so no `browserTarget`; a tool is refused each.
    static let browserSitesSamples: [Request] = [
        .browserSitesList(BrowserSitesProject(project: "/p")),
        .browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "example.com")),
        .browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r", answer: .deny)),
        .browserSitesClear(BrowserSitesClearParams(project: "/p", site: "example.com")),
        // #488: answering a person approval is the person's.
        .personApprovalAnswer(PersonApprovalAnswerParams(id: "r", allow: true)),
    ]

    /// Exhaustive on purpose (no `default`): a new `Request` case fails to compile here. Give it the next index, bump
    /// `kindCount`, and add a sample to `samples`.
    static func kind(of request: Request) -> Int {
        switch request {
        case .hello: 0
        case .projectAdd: 1
        case .hostBrowse: 2
        case .projectTrust: 3
        case .projectSetTrust: 4
        case .projectUpdateSetting: 5
        case .projectBranches: 6
        case .projectIconImage: 7
        case .projectImportIcon: 8
        case .projectIconCandidates: 9
        case .linkPreview: 10
        case .projectRename: 11
        case .projectRemove: 12
        case .sidebarApply: 13
        case .sessionCreate: 14
        case .sessionFork: 15
        case .sessionPreviewWorkspace: 16
        case .sessionArchive: 17
        case .sessionUnarchive: 18
        case .sessionRename: 19
        case .layoutApply: 20
        case .sessionMarkSeen: 21
        case .browserOpen: 22
        case .browserSetAppearance: 23
        case .agentPrompt: 24
        case .agentInterrupt: 25
        case .agentRespond: 26
        case .agentSubscribe: 27
        case .agentUnsubscribe: 28
        case .agentHistory: 29
        case .agentOpenInTerminal: 30
        case .agentReturnToRendered: 31
        case .agentClear: 32
        case .agentQueueSendNow: 33
        case .agentQueueCancel: 34
        case .agentQueueTake: 35
        case .taskOutput: 36
        case .taskStop: 37
        case .terminalOpen: 38
        case .terminalClose: 39
        case .terminalRestart: 40
        case .terminalResize: 41
        case .terminalSubscribe: 42
        case .terminalUnsubscribe: 43
        case .diffSubscribe: 44
        case .diffUnsubscribe: 45
        case .diffFile: 46
        case .filesList: 47
        case .filesRead: 48
        case .filesSearch: 49
        case .filesSubscribe: 50
        case .filesUnsubscribe: 51
        case .accountList: 52
        case .accountCreate: 53
        case .accountRename: 54
        case .accountRemove: 55
        case .accountRefresh: 56
        case .accountLogin: 57
        case .accountLoginSubmitCode: 58
        case .accountLoginCancel: 59
        case .sessionSetAccount: 60
        case .projectSetDefaultAccount: 61
        case .projectSetDefault: 62
        case .accountSetDefault: 63
        case .agentSetSettings: 64
        case .pairingApprove: 65
        case .pairingDeny: 66
        case .deviceList: 67
        case .deviceRevoke: 68
        case .remoteStatus: 69
        case .remoteConfigure: 70
        case .remoteInterfaces: 71
        case .invitationCreate: 72
        case .invitationCancel: 73
        case .daemonShutdown: 74
        case .hostCheckAccess: 75
        case .slotsSubscribe: 76
        case .slotsUnsubscribe: 77
        case .slotsPrioritize: 78
        case .slotsCancel: 79
        case .sub: 80
        case .unsub: 81
        case .attachmentBegin: 82
        case .attachmentFinish: 83
        case .attachmentCancel: 84
        case .attachmentRead: 85
        case .portsSubscribe: 86
        case .portsUnsubscribe: 87
        case .notificationsSubscribe: 88
        case .simulatorList: 89
        case .simulatorBoot: 90
        case .simulatorShutdown: 91
        case .simulatorAttach: 92
        case .simulatorDetach: 93
        case .simulatorControl: 94
        case .simulatorInput: 95
        case .simulatorScreenshot: 96
        case .hostSetSetting: 97
        case .simulatorSubscribe: 98
        case .simulatorUnsubscribe: 99
        case .simulatorRecover: 100
        case .simulatorButton: 101
        case .simulatorRotate: 102
        case .simulatorErase: 103
        case .simulatorOpenTab: 104
        case .simulatorSetTabDevice: 105
        case .simulatorUITree: 106
        case .simulatorApp: 107
        case .simulatorText: 108
        case .browserNavigate: 109
        case .browserBack: 110
        case .browserForward: 111
        case .browserReload: 112
        case .browserGeometry: 113
        case .browserInput: 114
        case .browserZoom: 115
        case .browserControl: 116
        case .simulatorFold: 117
        case .browserViewerAttach: 118
        case .browserNativeAnswer: 119
        case .browserMediaAttach: 120
        case .browserMediaDetach: 121
        case .simulatorFrameImage: 122
        case .browserCdp: 123
        case .browserSitesList: 124
        case .browserSitesRevoke: 125
        case .browserSitesAnswer: 126
        case .browserSitesClear: 127
        case .simulatorScreenshotRead: 128
        case .layoutReveal: 129
        case .attachmentDerive: 130
        case .browserInspectorOpen: 131
        case .browserInspectorClose: 132
        case .agentSetProvider: 133
        case .providersCheck: 134
        case .filesReadRange: 135
        case .filesWatch: 136
        case .filesUnwatch: 137
        case .personApprovalAnswer: 138
        case .previewOpen: 139
        case .daemonCancelDrain: 140
        case .slotsFollow: 141
        case .slotsUnfollow: 142
        case .slotsTimelines: 143
        case .sessionVisible: 144
        case .projectEmptyWorktreePool: 145
        case .diskUsage: 146
        case .diskReclaim: 147
        case .usageRefresh: 148
        case .slashCommandUsed: 149
        case .projectTrustFile: 150
        case .agentCompact: 151
        case .attachmentMovePending: 152
        case .attachmentDiscardPending: 153
        case .sessionReport: 154
        case .sessionSpawn: 155
        case .spawnApprovalAnswer: 156
        case .sessionRevokeSpawnBudget: 157
        case .sessionDetach: 158
        case .sessionList: 159
        case .sessionSend: 160
        case .heldMessageAnswer: 161
        case .sessionStop: 162
        }
    }
}
