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
        #expect(browser.count == 31)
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

    /// #1644: the notes are the person's words and nobody could get them back; the person closes the tab all the same.
    @Test func aToolCantCloseATabWithUnsentNotes() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let (noted, plain) = (try await openTab(rig, in: rig.mine), try await rig.f.store.openBrowserTab(
            url: "http://localhost:3/", region: nil, in: rig.mine.id, newID: BrowserTabID(host: ManagerFixture.host, local: "plain")))
        #expect(await rig.f.store.setBrowserNoteCount(2, of: noted))
        for ops: [LayoutOp] in [[.closeTab(.browser(noted))], [.closeTab(.browser(plain)), .closeTab(.browser(noted))]] {
            guard case .failure(let error) = await scoped(rig, .layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: ops))) else {
                Issue.record("closed"); return
            }
            #expect(error.code == .invalidRequest && error.message.contains("2 notes"))
        }
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.map(\.id) == [noted, plain])
        let unverified = await rig.handler.handle(
            .layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(noted))])), connection: UUID(), isRemote: false, scope: nil,
            unverified: true)
        guard case .failure = unverified else { Issue.record("closed by an unverified caller"); return }
        guard case .session = await scoped(rig, .layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.moveTab(.browser(noted), to: .main, at: nil)]))),
              case .session = await scoped(rig, .layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(plain))]))) else {
            Issue.record("a move or another tab's close was refused"); return
        }
        _ = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(noted))])))
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs == nil)
    }

    /// #1648: the same for a simulator tab, and the agent whose tool opened one.
    @Test func aSimulatorTabsNotesAndOpenerFollowTheSameRules() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let persons = try await rig.f.manager.openSimulatorTab(SimulatorOpenTabParams(sessionID: rig.mine.id))
        guard case .simulatorTab(let agents) = await scoped(rig, .simulatorOpenTab(SimulatorOpenTabParams(sessionID: rig.mine.id))) else {
            Issue.record("not opened"); return
        }
        let tabs = await rig.f.store.session(rig.mine.id)?.simulatorTabs
        #expect(tabs?.first { $0.id == persons }?.openedBy == nil)
        #expect(tabs?.first { $0.id == agents }?.openedBy == rig.scope.agentID)

        #expect(await rig.f.store.setSimulatorNoteCount(1, of: agents))
        let close = Request.layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.simulator(agents))]))
        guard case .failure(let error) = await scoped(rig, close) else { Issue.record("closed"); return }
        #expect(error.code == .invalidRequest && error.message.contains("holds 1 note the person"))
        guard case .session = await scoped(rig, .layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.simulator(persons))]))) else {
            Issue.record("a tab without notes stayed"); return
        }
        _ = await rig.handler.handle(close)
        #expect(await rig.f.store.session(rig.mine.id)?.simulatorTabs == nil)
    }

    /// #1648: an unverified local caller is no more the person here than on a page.
    @Test func anUnverifiedCallerReachesNoSimulatorNotes() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        for request in Self.simulatorNotesSamples(rig.mine.id) {
            let answer = await rig.handler.handle(request, connection: UUID(), isRemote: false, scope: nil, unverified: true)
            guard case .failure(let error) = answer else { Issue.record("\(request.method) passed"); continue }
            #expect(error.code == .personRequired, "\(request.method)")
            guard case .failure(let absent) = await rig.handler.handle(request) else { Issue.record("\(request.method) without simulators"); continue }
            #expect(absent.code == .simulatorUnavailable, "\(request.method)")
        }
        let tab = SimulatorTabID(host: ManagerFixture.host, local: "t")
        #expect(!rig.scope.admits(.simulatorNotes(SimulatorNotes(sessionID: rig.mine.id, tabID: tab, notes: []))))
    }

    /// #1644: the agent whose tool opened a tab is the one its notes go to; a tab that was there keeps what it had.
    @Test func aToolsNewTabNamesItsAgent() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let persons = try await openTab(rig, in: rig.mine)
        _ = await scoped(rig, .browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:1/")))
        _ = await scoped(rig, .browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:9/")))
        let tabs = try #require(await rig.f.store.session(rig.mine.id)?.browserTabs)
        #expect(tabs.count == 2)
        #expect(tabs.first { $0.id == persons }?.openedBy == nil)
        #expect(tabs.first { $0.id != persons }?.openedBy == rig.scope.agentID)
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
        let pointer = try #require(BrowserAgentPointer(kind: .move, x: 0, y: 0))
        #expect(!rig.scope.admits(.browserAgentPointer(BrowserAgentPointerEvent(sessionID: rig.mine.id, tabID: tab, pointer: pointer))))
        let click = BrowserSectionAction(sessionID: rig.mine.id, tabID: tab, item: BrowserIssueSectionTests.issue)
        #expect(!rig.scope.admits(.browserSectionAction(click)))
        #expect(!rig.scope.admits(.browserNotes(BrowserNotes(sessionID: rig.mine.id, tabID: tab, notes: []))))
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

    /// A handler built without the booted inventory has no samples (#1304).
    @Test func samplesWithoutAnInventoryAreEmpty() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let request = Request.slotsSimulatorSamples(SlotSimulatorParams(udid: "UDID"))
        #expect(await rig.handler.handle(request) == .slotSimulatorSamples([]))
    }

    /// A handler built without simulators refuses the person's shutdown (#1305).
    @Test func shutdownWithoutSimulatorsIsUnavailable() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let request = Request.slotsSimulatorShutdown(SlotSimulatorParams(udid: "UDID"))
        guard case .failure(let error) = await rig.handler.handle(request) else {
            Issue.record("answered without simulators")
            return
        }
        #expect(error.code == .simulatorUnavailable)
    }

    /// A handler built without simulators refuses the build queue's still (#1308).
    @Test func queueScreenshotWithoutSimulatorsIsUnavailable() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        guard case .failure(let error) = await rig.handler.handle(.slotsSimulatorScreenshot(SlotSimulatorParams(udid: "UDID"))) else {
            Issue.record("answered without simulators")
            return
        }
        #expect(error.code == .simulatorUnavailable)
    }

    /// A handler built without simulators refuses the person's keep (#1306).
    @Test func personKeepWithoutSimulatorsIsUnavailable() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        guard case .failure(let error) = await rig.handler.handle(.slotsSimulatorKeep(SlotSimulatorKeepParams(udid: "UDID"))) else {
            Issue.record("answered without simulators")
            return
        }
        #expect(error.code == .simulatorUnavailable)
    }

    /// `simulator_keep` (#1306): a tool names a device its checkout owns or its tools used in the last 30 min; another
    /// session's is refused like `simulator_erase`'s. None named = its own booted ones (the daemon resolves).
    @Test func aToolKeepsOnlyADeviceItsSessionOwnsOrUsed() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let pins = SimulatorPins()
        let keeper = SimulatorKeeper(pins: pins, ownedUDIDs: { _ in [] }, bootedUDIDs: { [] }, changed: {})
        let handler = RequestHandler(
            manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals, hostID: ManagerFixture.host,
            gate: .test, simulatorKeeper: keeper)
        func keep(_ udid: String?, session: SessionID? = nil) async -> Response {
            await handler.handle(
                .simulatorKeep(SimulatorKeepParams(sessionID: session ?? rig.mine.id, udid: udid)), connection: UUID(), isRemote: false,
                scope: rig.scope)
        }
        let device = "AAAAAAAA-0000-4000-8000-00000000000A"
        expectDenied(await keep(device), "not its own, not used")
        expectDenied(await keep(nil, session: rig.other.id), "another session")
        await pins.noteToolUse(session: rig.other.id, udid: device)
        expectDenied(await keep(device), "another session's tools used it")
        await pins.noteToolUse(session: rig.mine.id, udid: device.lowercased())
        for response in [await keep(device), await keep(nil)] {
            guard case .failure(let error) = response else { continue }
            #expect(!error.message.contains("not allowed for this tool"))
        }
    }

    /// The read loop's topic gate keys on `simulatorSessionID`: every `simulator.*` request must name a session, or a new
    /// kind added to `Request` but not to that switch would skip the gate.
    @Test func everySimulatorRequestNamesItsSession() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let simulatorSamples = Self.simulatorSamples(rig.mine.id, agent: nil)
        #expect(simulatorSamples.count == 34)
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
            .hostCheckDestination(HostDestinationParams(parent: "/", name: "x")),
            .hostRepositories(HostRepositoriesParams(path: "/")),
            .hostUsedRepositories(HostUsedRepositoriesParams(includesGuarded: true)),
            .projectClone(ProjectCloneParams(url: "o/r", parent: "/")), .projectCancelClone(ProjectCloneTarget(id: "c")),
            .projectCreate(ProjectCreateParams(name: "x", parent: "/")),
            .projectTrust(ProjectTrustTarget(projectID: project)),
            .projectSetTrust(SetTrustParams(projectID: project, hash: nil)),
            .projectTrustFile(TrustFileParams(projectID: project, file: ".mcp.json")),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project, key: .tint, user: .remove)),
            // ADR 0058: panel settings of a project are the person's to change.
            .projectSetPanelSetting(SetPanelSettingParams(projectID: project, panel: "prs", field: .every, user: .int(60))),
            .projectBranches(ProjectBranchesParams(projectID: project)),
            .projectIconImage(ProjectIconImageParams(projectID: project)),
            .projectImportIcon(ImportProjectIconParams(projectID: project, data: Data(), ext: "png")),
            .projectIconCandidates(ProjectIconCandidatesParams(projectID: project)),
            .projectEmptyWorktreePool(ProjectTarget(projectID: project)),
            .projectSimulatorServices(ProjectSimulatorServicesParams(projectID: project, set: ["icloud": true])),
            // #1382: allowed for its own session only (`toolProjectSettings`); another session's is denied.
            .projectSettings(ProjectSettingsParams(sessionID: rig.other.id, changes: [.tint: .remove])),
            // #1591: an agent submits, looks at and removes its own session's work only (`MergeQueueRequestTests`).
            .mergeQueueSubmit(MergeQueueSubmitParams(sessionID: rig.other.id, summary: "s")),
            .mergeQueueStatus(SessionTarget(sessionID: rig.other.id)),
            .mergeQueueRemove(MergeQueueRemoveParams(sessionID: rig.other.id)),
            // The rest is the person's, its own project's queue included.
            .mergeQueuePause(ProjectTarget(projectID: project)),
            .mergeQueueResume(ProjectTarget(projectID: project)),
            .mergeQueueLog(MergeQueueLogParams(projectID: project)),
            .mergeQueueAnswerConsent(MergeQueueConsentAnswerParams(projectID: project, requestID: "r", allow: true)),
            .mergeQueueForgetConsent(ProjectTarget(projectID: project)),
            .mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session, archives: true)),
            .mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: project)),
            .diskUsage(DiskUsageParams(projectID: project)),
            // #1734: its own project's is allowed (`+Disk`).
            .diskSkipped(DiskSkippedParams(projectID: ProjectID(host: host, local: "elsewhere"))),
            .diskReclaim(DiskReclaimParams(projectID: project, dryRun: true)),
            .linkPreview(LinkPreviewParams(url: "https://example.com")),
            .projectRename(ProjectRenameParams(projectID: project, name: "n")),
            .projectResetName(ProjectTarget(projectID: project)),
            .projectRemove(ProjectRemoveParams(projectID: project, removeWorktrees: false, force: true)),
            .projectOpenWorkspace(ProjectTarget(projectID: project)),
            .projectSetUp(ProjectTarget(projectID: project)),
            .projectDismissSetup(ProjectTarget(projectID: project)),
            .projectDismissSetupChange(DismissSetupChangeParams(projectID: project, change: "c")),
            // #1383: the setup chat's alone (`toolSetupTest`).
            .projectTestSetup(SessionTarget(sessionID: rig.other.id)),
            .projectRecordSetup(RecordSetupParams(sessionID: rig.other.id)),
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
            // Allowed only for the caller's own session (`SessionPlanTests`): another's plan is denied.
            .sessionPlan(SessionPlanParams(sessionID: rig.other.id, summary: "s", mode: .parallel, items: [SpawnPlanDraftItem(title: "t", purpose: "p")])),
            // The person's (#1069): a tool never answers a plan, ends one or sets a project's policy.
            .sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: session, planID: "p", answer: .allow)),
            // #1732: an agent asks from its own session (`ProjectRequestTests`) and never answers, its own request included.
            .sessionRequestProject(ProjectRequestParams(sessionID: rig.other.id, kind: .folder, path: "/", reason: "r")),
            .sessionAnswerProjectRequest(ProjectRequestAnswerParams(sessionID: session, requestID: "r", answer: .allow)),
            .sessionRevokePlan(SessionTarget(sessionID: session)),
            .projectSetPlanApproval(ProjectPlanApprovalParams(projectID: rig.other.projectID, value: .allow)),
            // The person's (#704): a tool never detaches a child from its parent.
            .sessionDetach(SessionTarget(sessionID: session)),
            // Allowed only for the caller's own attached children (`SessionChildControlTests`): not a session that isn't one.
            .sessionStop(SessionTarget(sessionID: rig.other.id)),
            // Allowed only from the caller's own session (`SessionMessageToolTests`): another's is denied.
            .sessionList(SessionListParams(sessionID: rig.other.id)),
            .sessionSend(SessionSendParams(sessionID: rig.other.id, to: session, text: "x")),
            // A shim (ADR 0062), still the person's: refused for a tool before it answers `notFound`.
            .heldMessageAnswer(HeldMessageAnswerParams(messageID: "m", release: true)),
            .layoutApply(LayoutApplyParams(sessionID: session, op: .closeTab(.agent(agent)))),
            .layoutReveal(LayoutRevealParams(sessionID: rig.other.id, surface: .diff)),
            .sessionMarkSeen(SessionSeenParams(sessionID: session)),
            // #1374: running the project's setup command is the person's.
            .sessionRunSetup(SessionTarget(sessionID: session)),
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
            .agentToolResults(AgentToolResultsParams(agentID: agent, toolUseIDs: ["t"])),
            // Allowed over this host (`ToolHistoryAccessTests`, ADR 0037): another host's ids are denied.
            .historySearch(HistorySearchParams(query: "needle", sessionID: SessionID(host: HostID(rawValue: "away"), local: "s"))),
            .historyRead(HistoryReadParams(agentID: AgentID(host: HostID(rawValue: "away"), local: "a"))),
            .agentClear(target),
            // #1454: the person's; an agent gets its own way to add one, behind consent.
            .agentCreate(AgentCreateParams(sessionID: session, prompt: "hi")),
            .agentClose(AgentCloseParams(agentID: agent, force: true)),
            .agentReopen(target),
            .agentRename(AgentRenameParams(agentID: agent, name: "n")),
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
            .terminalTheme(TerminalThemeParams(sessionID: session, scheme: .light)),
            .terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 1)),
            .terminalUnsubscribe(terminalTarget),
            .diffSubscribe(DiffSubscribeParams(sessionID: session)),
            .diffUnsubscribe(DiffSubscribeParams(sessionID: session)),
            .diffFile(DiffFileParams(sessionID: rig.other.id, path: "a")),
            // #1153: a card's bytes are the person's: even in its own session a tool reads with `files.read`.
            .diffBlob(DiffBlobParams(sessionID: rig.mine.id, path: "a", side: .current)),
            // #1154: likewise a commit's diff, and the commit list it reads from.
            .diffCommit(DiffCommitParams(sessionID: rig.mine.id, sha: String(repeating: "a", count: 40))),
            .filesList(FilePathParams(sessionID: rig.other.id, path: "")),
            .filesRead(FilePathParams(sessionID: rig.other.id, path: "a")),
            .filesSearch(FileSearchParams(sessionID: rig.other.id, query: "a")),
            .filesSubscribe(SessionTarget(sessionID: session)),
            .filesUnsubscribe(SessionTarget(sessionID: session)),
            // A preview's chunks and follows are the person's: even in its own session a tool reads with `files.read`.
            .filesReadRange(FileRangeParams(sessionID: rig.mine.id, path: "a", offset: 0, length: 1)),
            .filesWatch(FilePathParams(sessionID: rig.mine.id, path: "a")),
            .filesUnwatch(FilePathParams(sessionID: rig.mine.id, path: "a")),
            // #1168, ADR 0038: editing is the person's, even its own session's files (agents edit with their own tools).
            .editorOpen(EditorOpenParams(sessionID: rig.mine.id, path: "a")),
            .editorEdit(EditorEditParams(sessionID: rig.mine.id, bufferID: "b", epoch: "e", baseRevision: 0, ops: [])),
            .editorClose(EditorBufferTarget(sessionID: rig.mine.id, bufferID: "b")),
            .editorSaveCopy(EditorSaveCopyParams(sessionID: rig.mine.id, bufferID: "b", path: "copy")),
            // #1174: a tool reads its own session's selections only (`EditorToolsEndToEndTests`), never reports one.
            .editorSelect(EditorSelectParams(sessionID: rig.mine.id, bufferID: "b", epoch: "e", revision: 0, location: 0, length: 0)),
            .editorSelection(SessionTarget(sessionID: rig.other.id)),
            // #475: allowed in its own session only (`PreviewTabRequestTests`).
            .previewOpen(PreviewOpenParams(sessionID: rig.other.id, path: "a")),
            // #1426: the agent tools list, check, open and read panels of their own session only (`PanelToolRequestTests`);
            // `panel.setState` is the person's toolbar. #1416 (ADR 0050): `panel.act` never comes from a tool, even in its own
            // session (a program's output or a prompt injection must never reach a verb).
            .panelOpen(PanelOpenParams(sessionID: rig.other.id, panel: "prs")),
            .panelList(PanelListParams(sessionID: rig.other.id)),
            .panelCheck(PanelCheckParams(sessionID: rig.other.id, panel: "prs")),
            .panelSetState(PanelSetStateParams(sessionID: rig.mine.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"), state: [:])),
            .panelSetColumns(PanelSetColumnsParams(
                sessionID: rig.mine.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"), table: "t", columns: nil)),
            .panelView(PanelTabTarget(sessionID: rig.other.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"))),
            .panelAct(PanelActParams(
                sessionID: rig.mine.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"),
                input: .action(PanelVerb(verb: "session.create"), rows: nil))),
            // #1417: approving a project panel lets its program run: never a tool's to give.
            .panelTrust(PanelTrustParams(sessionID: rig.mine.id, panel: "prs", hash: "h")),
            // #1663: what is loaded from the web for a panel, and from whom, is the person's to say.
            .panelImage(PanelImageParams(
                sessionID: rig.mine.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"), url: "https://images.example/a.png")),
            .panelSetImageHost(PanelImageHostParams(
                sessionID: rig.mine.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"), host: "images.example", allowed: true)),
            .panelSetImageHost(PanelImageHostParams(panel: "prs", projectID: nil, host: "images.example", allowed: true)),
            // #1427: a picture answer is a Mac app's, never a tool's.
            .panelRenderAnswer(PanelRenderAnswerParams(token: "t", png: Data([1]))),
            // #1429: Settings > Panels and approving from there are the person's.
            .panelCatalog(PanelCatalogParams()),
            .panelCatalog(PanelCatalogParams(projectID: project)),
            // #1430: copying, keeping and removing the person's panels is theirs.
            .panelCustomize(PanelBundledParams(panel: "prs")),
            .panelCompare(PanelBundledParams(panel: "prs")),
            // #1569: the settings form's own question; an agent tries a prop's choices with `panel.check`.
            .panelChoices(PanelChoicesParams(sessionID: rig.mine.id, panel: "prs", prop: "view")),
            .panelChoices(PanelChoicesParams(panel: "prs", prop: "view")),
            .panelKeepCustomized(PanelKeepCustomizedParams(panel: "prs", version: "v")),
            .panelResetToBundled(PanelBundledParams(panel: "prs")),
            .panelTrust(PanelTrustParams(projectID: project, panel: "prs", hash: "h")),
            // #1419: a rerun is the person's menu item or Retry; the agent tools (#1426) check panels their own way.
            .panelRefresh(PanelTabTarget(sessionID: rig.mine.id, tabID: PanelTabID(host: rig.mine.id.host, local: "pn"))),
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
            .pushRegister(PushRegisterParams(relay: PushRelay.defaultOrigin, id: "r", key: "k", kinds: [])), .pushUnregister,
            .pushTest(PushTestParams()),
            .remoteStatus,
            .remoteConfigure(RemoteConfigureParams(enabled: true)),
            .remoteInterfaces,
            .invitationCreate,
            .invitationCancel(id: "i"),
            .daemonShutdown(DaemonShutdownParams(restart: false)),
            .daemonCancelDrain,
            .hostCheckAccess,
            .vmImageStatus, .vmImageSetup(VMImageSetupParams()), .vmImageCancel, .vmImageDelete(VMImageDeleteParams(build: "27A1")),
            .projectSetXcode(ProjectXcodeParams(projectID: project, xcode: "27.2")),
            .sessionSetXcode(SessionXcodeParams(sessionID: session, xcode: "27.2")), .xcodeList,
            .projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project, allowed: true)),
            .providersCheck,
            .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false))),
            .hostSetUserShims(HostUserShimsParams(installed: true)),
            .slotsSubscribe,
            .slotsUnsubscribe,
            .slotsPrioritize(SlotPrioritizeParams(sessionID: session, minutes: 30)),
            .slotsCancel(SlotCancelParams(jobID: "build:1")),
            .slotsFollow(SlotFollowParams(jobID: "build:1")),
            .slotsUnfollow(SlotFollowParams(jobID: "build:1")),
            .slotsTimelines,
            .slotsSimulatorSamples(SlotSimulatorParams(udid: "UDID")),
            .slotsSimulatorShutdown(SlotSimulatorParams(udid: "UDID")),
            .slotsSimulatorKeep(SlotSimulatorKeepParams(udid: "UDID")),
            .slotsSimulatorScreenshot(SlotSimulatorParams(udid: "UDID")),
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
            .clientActivity(ClientActivityParams(state: .active)),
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
            .simulatorPointer(SimulatorPointerParams(sessionID: session, udid: "UDID", events: [.begin])),
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session, udid: "UDID", attachTo: agent)),
            .simulatorSubscribe(SessionTarget(sessionID: session)),
            .simulatorUnsubscribe(SessionTarget(sessionID: session)),
            .simulatorRecover(device),
            .simulatorButton(SimulatorButtonParams(sessionID: session, udid: "UDID", button: .home)),
            .simulatorRotate(SimulatorRotateParams(sessionID: device.sessionID, udid: device.udid)),
            .simulatorErase(device),
            .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session)),
            .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session, tabID: SimulatorTabID(host: session.host, local: "t"), udid: "UDID")),
            .simulatorUITree(device),
            .simulatorApp(SimulatorAppParams(sessionID: session, udid: "UDID", action: .launch, value: "com.apple.Preferences")),
            .simulatorText(SimulatorTextParams(sessionID: session, udid: "UDID", text: "hi")),
            .simulatorFold(SimulatorFoldParams(sessionID: session, udid: "UDID", angle: 90)),
            .simulatorFrameImage(SimulatorFrameImageParams(sessionID: session, udid: "UDID", frameID: "f")),
            .simulatorScreenshotRead(SimulatorScreenshotReadParams(sessionID: session, udid: "UDID", id: "a", offset: 0, length: 1)),
            .simulatorEnsure(SimulatorEnsureParams(sessionID: session, type: "iPhone 17")),
            .simulatorKeep(SimulatorKeepParams(sessionID: session)),
            .simulatorServices(SimulatorServicesParams(sessionID: session, set: ["icloud": true])),
            .simulatorSetSound(SimulatorSoundParams(sessionID: session, udid: "UDID", on: true)),
        ] + simulatorNotesSamples(session)
    }

    /// The `simulator.*` kinds a tool may send for its own session (spec #291); the rest stay denied.
    static let allowedSimulatorMethods: Set<String> = [
        "simulator.list", "simulator.boot", "simulator.shutdown", "simulator.attach", "simulator.detach", "simulator.input",
        "simulator.button", "simulator.control", "simulator.screenshot", "simulator.uiTree", "simulator.app", "simulator.text",
        "simulator.fold", "simulator.rotate", "simulator.recover", "simulator.openTab", "simulator.setTabDevice",
        "simulator.frameImage", "simulator.ensure",
        "simulator.keep", "simulator.services",
    ]

    static let kindCount = 264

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
            .browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: true)), .browserSleepPicture(target),
            .browserFind(BrowserFindParams(tabID: tab, text: "a")), .browserSetHeld(BrowserSetHeldParams(tabID: tab, held: true)),
        ] + browserNotesSamples(tab) + [
            // #416: the inspector and its surface are the person's.
            .browserInspectorOpen(target), .browserInspectorClose(target),
            .browserGeometry(BrowserGeometryParams(tabID: tab, w: 800, h: 600, surface: .inspector)),
            .browserInput(BrowserInputParams(tabID: tab, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"], surface: .inspector)),
        ]
    }

    /// Every `simulator.notes.*` request once (#1648).
    static func simulatorNotesSamples(_ session: SessionID, tab local: String = "t") -> [Request] {
        let tab = SimulatorTabID(host: session.host, local: local)
        let target = SimulatorNotesTarget(sessionID: session, tabID: tab)
        return [
            .simulatorNotesList(target), .simulatorNotesAdd(SimulatorNoteAddParams(sessionID: session, tabID: tab, udid: "UDID", x: 0, y: 0, text: "n")),
            .simulatorNotesEdit(SimulatorNoteEditParams(sessionID: session, tabID: tab, id: "n", text: "n")),
            .simulatorNotesRemove(SimulatorNoteTarget(sessionID: session, tabID: tab, id: "n")), .simulatorNotesClear(target),
            .simulatorNotesSetAgent(SimulatorNoteAgentParams(sessionID: session, tabID: tab, agentID: nil)),
            .simulatorNotesSend(SimulatorNoteSendParams(sessionID: session, tabID: tab)),
        ]
    }

    /// Every `browser.notes.*` request once (#1644).
    static func browserNotesSamples(_ tab: BrowserTabID) -> [Request] {
        let query = PageElementQuery(x: 0.5, y: 0.5)
        return [
            .browserNotesLookup(BrowserNoteLookupParams(tabID: tab, query: query)), .browserNotesList(BrowserTabTarget(tabID: tab)),
            .browserNotesAdd(BrowserNoteAddParams(tabID: tab, query: query, text: "n")),
            .browserNotesEdit(BrowserNoteEditParams(tabID: tab, id: "n", text: "n")),
            .browserNotesRemove(BrowserNoteTarget(tabID: tab, id: "n")), .browserNotesClear(BrowserTabTarget(tabID: tab)),
            .browserNotesSetAgent(BrowserNoteAgentParams(tabID: tab, agentID: nil)), .browserNotesSend(BrowserNoteSendParams(tabID: tab)),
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
        case .hostCheckDestination: 249
        case .hostRepositories: 260
        case .hostUsedRepositories: 263
        case .projectClone: 255
        case .projectCancelClone: 256
        case .projectCreate: 259
        case .sessionRequestProject: 261
        case .sessionAnswerProjectRequest: 262
        case .projectTrust: 3
        case .projectSetTrust: 4
        case .projectUpdateSetting: 5
        case .projectSetPanelSetting: 212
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
        case .browserSetKeepAwake: 241
        case .browserSleepPicture: 242
        case .browserFind: 243
        case .browserSetHeld: 246
        case .browserNotesLookup: 226
        case .browserNotesList: 227
        case .browserNotesAdd: 228
        case .browserNotesEdit: 229
        case .browserNotesRemove: 230
        case .browserNotesClear: 231
        case .browserNotesSetAgent: 232
        case .browserNotesSend: 233
        case .agentPrompt: 24
        case .agentInterrupt: 25
        case .agentRespond: 26
        case .agentSubscribe: 27
        case .agentUnsubscribe: 28
        case .agentHistory: 29
        case .agentToolResults: 248
        case .agentClear: 30
        case .agentCreate: 208
        case .agentClose: 209
        case .agentReopen: 210
        case .agentRename: 211
        case .agentQueueSendNow: 31
        case .agentQueueCancel: 32
        case .agentQueueTake: 33
        case .taskOutput: 34
        case .taskStop: 35
        case .terminalOpen: 36
        case .terminalClose: 37
        case .terminalRestart: 38
        case .terminalResize: 39
        case .terminalTheme: 196
        case .terminalSubscribe: 40
        case .terminalUnsubscribe: 41
        case .diffSubscribe: 42
        case .diffUnsubscribe: 43
        case .diffFile: 44
        case .diffBlob: 179
        case .diffCommit: 180
        case .filesList: 45
        case .filesRead: 46
        case .filesSearch: 47
        case .filesSubscribe: 48
        case .filesUnsubscribe: 49
        case .accountList: 50
        case .accountCreate: 51
        case .accountRename: 52
        case .accountRemove: 53
        case .accountRefresh: 54
        case .accountLogin: 55
        case .accountLoginSubmitCode: 56
        case .accountLoginCancel: 57
        case .sessionSetAccount: 58
        case .projectSetDefaultAccount: 59
        case .projectSetDefault: 60
        case .accountSetDefault: 61
        case .agentSetSettings: 62
        case .pairingApprove: 63
        case .pairingDeny: 64
        case .deviceList: 65
        case .deviceRevoke: 66
        case .pushRegister: 174
        case .pushUnregister: 175
        case .pushTest: 177
        case .clientActivity: 176
        case .remoteStatus: 67
        case .remoteConfigure: 68
        case .remoteInterfaces: 69
        case .invitationCreate: 70
        case .invitationCancel: 71
        case .daemonShutdown: 72
        case .hostCheckAccess: 73
        case .vmImageStatus: 163
        case .vmImageSetup: 164
        case .vmImageCancel: 165
        case .vmImageDelete: 166
        case .projectSetXcode: 167
        case .sessionSetXcode: 168
        case .xcodeList: 169
        case .slotsSubscribe: 74
        case .slotsUnsubscribe: 75
        case .slotsPrioritize: 76
        case .slotsCancel: 77
        case .sub: 78
        case .unsub: 79
        case .attachmentBegin: 80
        case .attachmentFinish: 81
        case .attachmentCancel: 82
        case .attachmentRead: 83
        case .portsSubscribe: 84
        case .portsUnsubscribe: 85
        case .notificationsSubscribe: 86
        case .simulatorList: 87
        case .simulatorBoot: 88
        case .simulatorShutdown: 89
        case .simulatorAttach: 90
        case .simulatorDetach: 91
        case .simulatorControl: 92
        case .simulatorInput: 93
        case .simulatorPointer: 207
        case .simulatorScreenshot: 94
        case .hostSetSetting: 95
        case .simulatorSubscribe: 96
        case .simulatorUnsubscribe: 97
        case .simulatorRecover: 98
        case .simulatorButton: 99
        case .simulatorRotate: 100
        case .simulatorErase: 101
        case .simulatorOpenTab: 102
        case .simulatorSetTabDevice: 103
        case .simulatorUITree: 104
        case .simulatorApp: 105
        case .simulatorText: 106
        case .browserNavigate: 107
        case .browserBack: 108
        case .browserForward: 109
        case .browserReload: 110
        case .browserGeometry: 111
        case .browserInput: 112
        case .browserZoom: 113
        case .browserControl: 114
        case .simulatorFold: 115
        case .browserViewerAttach: 116
        case .browserNativeAnswer: 117
        case .browserMediaAttach: 118
        case .browserMediaDetach: 119
        case .simulatorFrameImage: 120
        case .simulatorEnsure: 161
        case .browserCdp: 121
        case .browserSitesList: 122
        case .browserSitesRevoke: 123
        case .browserSitesAnswer: 124
        case .browserSitesClear: 125
        case .simulatorScreenshotRead: 126
        case .layoutReveal: 127
        case .attachmentDerive: 128
        case .browserInspectorOpen: 129
        case .browserInspectorClose: 130
        case .agentSetProvider: 131
        case .providersCheck: 132
        case .filesReadRange: 133
        case .filesWatch: 134
        case .filesUnwatch: 135
        case .editorOpen: 181
        case .editorEdit: 182
        case .editorClose: 183
        case .editorSaveCopy: 184
        case .editorSelect: 185
        case .editorSelection: 186
        case .personApprovalAnswer: 136
        case .previewOpen: 137
        case .panelOpen: 197
        case .panelSetState: 198
        case .panelAct: 199
        case .panelView: 200
        case .panelTrust: 201
        case .panelRefresh: 202
        case .panelList: 203
        case .panelCheck: 204
        case .panelRenderAnswer: 205
        case .panelCatalog: 206
        case .panelCustomize: 208
        case .panelCompare: 209
        case .panelKeepCustomized: 210
        case .panelResetToBundled: 211
        case .daemonCancelDrain: 138
        case .slotsFollow: 139
        case .slotsUnfollow: 140
        case .slotsTimelines: 141
        case .slotsSimulatorSamples: 187
        case .slotsSimulatorShutdown: 188
        case .simulatorKeep: 189
        case .slotsSimulatorKeep: 190
        case .slotsSimulatorScreenshot: 191
        case .simulatorServices: 192
        case .projectSimulatorServices: 193
        case .sessionVisible: 142
        case .projectEmptyWorktreePool: 143
        case .diskUsage: 144
        case .diskReclaim: 145
        case .usageRefresh: 146
        case .slashCommandUsed: 147
        case .projectTrustFile: 148
        case .agentCompact: 149
        case .attachmentMovePending: 150
        case .attachmentDiscardPending: 151
        case .sessionReport: 152
        case .sessionSpawn: 153
        case .sessionPlanAnswer: 154
        case .sessionRevokePlan: 155
        case .sessionPlan: 170
        case .projectSetPlanApproval: 171
        case .projectSetUITestsScreen: 172
        case .hostSetUserShims: 173
        case .sessionDetach: 156
        case .sessionList: 157
        case .sessionSend: 158
        case .heldMessageAnswer: 159
        case .sessionStop: 160
        case .historySearch: 162
        case .historyRead: 178
        case .sessionRunSetup: 194
        case .projectSettings: 195
        case .mergeQueueSubmit: 213
        case .mergeQueueStatus: 214
        case .mergeQueueRemove: 215
        case .mergeQueuePause: 216
        case .mergeQueueResume: 217
        case .mergeQueueLog: 218
        case .mergeQueueAnswerConsent: 219
        case .mergeQueueForgetConsent: 220
        case .mergeQueueSetArchiveWhenLanded: 221
        case .mergeQueueUpdateFolder: 222
        case .panelChoices: 223
        case .simulatorSetSound: 224
        case .projectOpenWorkspace: 225
        case .projectResetName: 254
        case .simulatorNotesList: 234
        case .simulatorNotesAdd: 235
        case .simulatorNotesEdit: 236
        case .simulatorNotesRemove: 237
        case .simulatorNotesClear: 238
        case .simulatorNotesSetAgent: 239
        case .simulatorNotesSend: 240
        case .panelImage: 244
        case .panelSetImageHost: 245
        case .panelSetColumns: 247
        case .projectSetUp: 250
        case .projectDismissSetup: 251
        case .projectTestSetup: 252
        case .diskSkipped: 253
        case .projectDismissSetupChange: 257
        case .projectRecordSetup: 258
        }
    }
}
