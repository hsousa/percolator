import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `RequestHandler` routes the tab requests (#319) to `BrowserService`: tool connections as the agent, everyone else as
/// the person; geometry answers the applied viewport. `Daemon` starts the service before serving and stops it on `stop`.
@Suite(.timeLimit(.minutes(1))) struct BrowserRequestRoutingTests {
    struct Rig {
        let f: ManagerFixture
        let fake: FakeBrowserHost
        let service: BrowserService
        let handler: RequestHandler
        let session: Session
        let tab: BrowserTabID
        let scope: ToolScope

        /// `files`: a `FileService` whose home is the fixture's temp folder (local file paths, #931).
        static func make(files: Bool = false) async throws -> Rig {
            let f = try await ManagerFixture.make()
            let fake = FakeBrowserHost()
            let client = BrowserHostClient(launcher: fake, bundledBuild: "build-1", restartDelay: .milliseconds(10))
            let service = BrowserService(store: f.store, hub: f.hub, client: client)
            await service.start()
            let agents = f.agents
            let fileService = files ? FileService(
                store: f.store, clock: ManualClock(), hub: f.hub, touched: { await agents.touchedPaths(in: $0) }, home: f.temp.url.path,
                followers: FileFollowers(watching: FakeWatching(), clock: ManualClock())
            ) : nil
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, files: fileService, hostID: ManagerFixture.host,
                gate: .test, browser: service
            )
            let session = try await f.rootSession(named: "mine")
            guard case .browserTab(let tab) = await handler.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: "https://a.test/"))) else {
                throw SetupFailed()
            }
            let scope = ToolScope(sessionID: session.id, agentID: try #require(session.agents.first?.id))
            return Rig(f: f, fake: fake, service: service, handler: handler, session: session, tab: tab, scope: scope)
        }

        func teardown() async {
            await service.stop()
            await f.terminals.shutdown()
            f.temp.remove()
        }

        var target: BrowserTabTarget { BrowserTabTarget(tabID: tab) }
        func scoped(_ request: Request) async -> Response {
            await handler.handle(request, connection: UUID(), isRemote: false, scope: scope)
        }
        func person(_ request: Request) async -> Response {
            await handler.handle(request, connection: UUID(), isRemote: false)
        }
        /// A local, non-tool connection the enforcing person gate doesn't know as the person (#520).
        func unverified(_ request: Request, connection: UUID = UUID()) async -> Response {
            await handler.handle(request, connection: connection, isRemote: false, scope: nil, unverified: true)
        }

        /// Waits for `condition` (bounded by the test's time limit, `waitFor`).
        func until(_ condition: @Sendable () async -> Bool) async -> Bool {
            await waitFor(condition)
        }
    }

    struct SetupFailed: Error {}

    /// Runs `body` on a fresh rig and always awaits its teardown (also when `body` throws).
    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func expectFailure(_ code: ProtocolError.Code, _ response: Response, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .failure(let error) = response else {
            Issue.record("expected \(code), got \(response)", sourceLocation: sourceLocation)
            return
        }
        #expect(error.code == code, "\(error.message)", sourceLocation: sourceLocation)
    }

    // MARK: Origin

    @Test func personRequestsGoOutAsThePerson() async throws {
        try await withRig { rig in
            #expect(await rig.person(.browserReload(rig.target)) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "person")
            #expect(rig.fake.requests(op: BrowserHostOp.reload).first?.args["origin"] == "person")
            #expect(await rig.person(.browserBack(rig.target)) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.back).first?.args["origin"] == "person")
            #expect(await rig.person(.browserForward(rig.target)) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.forward).first?.args["origin"] == "person")
            #expect(await rig.person(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.nav).first?.args == ["url": "https://b.test/", "origin": "person"])
            #expect(await rig.person(.browserZoom(BrowserZoomParams(tabID: rig.tab, level: 1))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.zoom).count == 1)
            let move = ["type": "mouse", "phase": "move", "x": "1", "y": "1"]
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: move))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == 1)
            #expect(await rig.person(.browserControl(rig.target)) == .accepted)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive != true, "a person never sets agentActive")
        }
    }

    /// Geometry answers `browserViewport` with what the host applied (not what was asked).
    @Test func geometryAnswersTheAppliedViewport() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.geometry, ok: true, result: ["w": "800", "h": "600", "backing": "2"])
            let response = await rig.person(.browserGeometry(BrowserGeometryParams(tabID: rig.tab, w: 801, h: 601, scale: 2)))
            #expect(response == .browserViewport(BrowserViewport(w: 800, h: 600, scale: 2)))
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.viewport == BrowserViewport(w: 800, h: 600, scale: 2))
        }
    }

    @Test func toolRequestsGoOutAsTheAgentAndATakeoverStopsThem() async throws {
        try await withRig { rig in
            #expect(await rig.scoped(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "agent")
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["url"] == "https://b.test/")
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive == true)
            #expect(await rig.scoped(.browserReload(rig.target)) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.reload).first?.args["origin"] == "agent")
            // The person takes over: the agent's next request fails once, nothing reaches the host, then it proceeds.
            #expect(await rig.person(.browserControl(rig.target)) == .accepted)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive == false)
            expectFailure(.browserTaken, await rig.scoped(.browserBack(rig.target)))
            #expect(rig.fake.requests(op: BrowserHostOp.back).isEmpty)
            #expect(await rig.scoped(.browserBack(rig.target)) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.back).first?.args["origin"] == "agent")
        }
    }

    /// The gate admits only the agent browser tools' ops: a tool connection's geometry/input/zoom/control never reach
    /// the service.
    @Test func toolConnectionsCannotDriveThePersonOps() async throws {
        try await withRig { rig in
            let denied: [Request] = [
                .browserGeometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10)),
                .browserInput(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"])),
                .browserZoom(BrowserZoomParams(tabID: rig.tab, level: 1)),
                .browserControl(rig.target)
            ]
            for request in denied {
                guard case .failure(let error) = await rig.scoped(request) else {
                    Issue.record("expected \(request.method) denied"); continue
                }
                #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
            }
            #expect(rig.fake.launchCount == 0, "nothing reached the host")
        }
    }

    /// #416: the person opens and closes the inspector and drives its surface; a tool connection reaches none of it.
    @Test func theInspectorIsThePersonsOnly() async throws {
        try await withRig { rig in
            #expect(await rig.person(.browserReload(rig.target)) == .accepted)
            for request in [Request.browserInspectorOpen(rig.target), .browserInspectorClose(rig.target),
                            .browserGeometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10, surface: .inspector))] {
                guard case .failure(let error) = await rig.scoped(request) else { Issue.record("expected \(request.method) denied"); continue }
                #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
            }
            #expect(rig.fake.requests(op: BrowserHostOp.inspectorOpen).isEmpty)
            #expect(await rig.person(.browserInspectorOpen(rig.target)) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.inspectorOpen).count == 1)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.inspector == BrowserInspector())
            let response = await rig.person(.browserGeometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10, surface: .inspector)))
            #expect(response == .browserViewport(BrowserViewport(w: 10, h: 10, scale: 1)))
            #expect(rig.fake.requests(op: BrowserHostOp.geometry).last?.tab == BrowserHostSurface.inspector(of: rig.tab.local))
            #expect(await rig.person(.browserInspectorClose(rig.target)) == .accepted)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.inspector == nil)
        }
    }

    // MARK: Validation and races

    /// Bad input never reaches the host: the handler answers `invalidRequest`.
    @Test func invalidRequestsAreRefusedBeforeTheHost() async throws {
        try await withRig { rig in
            expectFailure(.invalidRequest, await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse"]))))
            expectFailure(.invalidRequest, await rig.person(.browserInput(BrowserInputParams(
                tabID: rig.tab, args: ["type": "magnify", "phase": "change", "x": "1", "y": "2", "magnification": "11.0"]))))
            expectFailure(.invalidRequest, await rig.person(.browserGeometry(BrowserGeometryParams(tabID: rig.tab, w: 0, h: 10))))
            expectFailure(.invalidRequest, await rig.person(.browserZoom(BrowserZoomParams(tabID: rig.tab, level: 11))))
            expectFailure(.invalidRequest, await rig.person(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "file://server/etc/passwd"))))
            #expect(rig.fake.launchCount == 0, "nothing reached the host")
        }
    }

    @Test func anUnknownTabIsNotFound() async throws {
        try await withRig { rig in
            expectFailure(.notFound, await rig.person(.browserReload(BrowserTabTarget(tabID: BrowserTabID(host: ManagerFixture.host, local: "nope")))))
        }
    }

    /// The gate admitted the agent's request, then the tab closed while the host made it: `notFound`, host tab destroyed.
    @Test func aTabClosedAfterTheGateAdmittedTheRequestIsNotFound() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let handler = rig.handler, scope = rig.scope, tab = rig.tab
            let request = Task {
                await handler.handle(.browserReload(BrowserTabTarget(tabID: tab)), connection: UUID(), isRemote: false, scope: scope)
            }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 }, "admitted: the create is in flight")
            try await rig.f.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            let create = try #require(rig.fake.requests(op: BrowserHostOp.tabCreate).last)
            rig.fake.sendReply(BrowserHostReply(id: create.id, ok: true))
            expectFailure(.notFound, await request.value)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
            #expect(rig.fake.requests(op: BrowserHostOp.reload).isEmpty)
        }
    }

    // MARK: Native UI (#344)

    /// `browser.viewer.attach` / `browser.native.answer`: a local, non-tool connection only (remote, tool and
    /// connection-less callers `invalidRequest`, nothing reaches the service or the host); the connection's end detaches it.
    @Test func viewerAttachAndAnswersAreForLocalViewersOnly() async throws {
        try await withRig { rig in
            let attach = Request.browserViewerAttach(BrowserViewerAttachParams(tabID: rig.tab, attached: true))
            let answer = Request.browserNativeAnswer(BrowserNativeAnswerParams(tabID: rig.tab, id: 1, answer: .index(-1)))
            let paths = Request.browserNativeAnswer(BrowserNativeAnswerParams(tabID: rig.tab, id: 1, answer: .paths(["/etc/passwd"])))
            for request in [attach, answer, paths] {
                expectFailure(.invalidRequest, await rig.handler.handle(request, connection: UUID(), isRemote: true))
                expectFailure(.invalidRequest, await rig.scoped(request))
                expectFailure(.invalidRequest, await rig.handler.handle(request))  // no connection to view from
            }
            #expect(!(await rig.service.isViewed(rig.tab)), "no refused attach registered a viewer")
            let connection = UUID()
            guard case .accepted = await rig.handler.handle(attach, connection: connection, isRemote: false) else {
                Issue.record("local attach refused")
                return
            }
            #expect(await rig.service.isViewed(rig.tab))
            expectFailure(.invalidRequest, await rig.handler.handle(answer, connection: connection, isRemote: false))  // no such prompt
            await rig.handler.connectionEnded(connection)
            #expect(!(await rig.service.isViewed(rig.tab)))
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).isEmpty, "no host tab: nothing reached the host")
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty && rig.fake.launchCount == 0)
        }
    }

    /// #317 through the handler: `browser.input` carries exactly one of `args`/`remote`; remote copy answers
    /// `browserSelection`; media attach/detach need a connection (a bare call has no viewer); remote input and media are
    /// a viewer's, never a tool's.
    @Test func mediaAndRemoteInputGoThroughTheHandler() async throws {
        try await withRig { rig in
            await rig.service.installMedia(ids: VideoStreamIDs())
            #expect(await rig.person(.browserReload(rig.target)) == .accepted)
            let raw = ["type": "focus", "on": "true"]
            expectFailure(.invalidRequest, await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab))))
            expectFailure(.invalidRequest, await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: raw, remote: .copy))))
            rig.fake.reply(for: BrowserHostOp.remoteInput, ok: true, result: ["text": "sel"])
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, remote: .copy))) == .browserSelection(BrowserSelection(text: "sel")))
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, remote: .text("a")))) == .accepted)
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: raw))) == .accepted)
            let attach = Request.browserMediaAttach(BrowserMediaAttachParams(tabID: rig.tab, maxPixels: 4096, maxFps: 30, codecs: [.h264]))
            let detach = Request.browserMediaDetach(BrowserMediaDetachParams(tabID: rig.tab))
            for request in [attach, detach, .browserInput(BrowserInputParams(tabID: rig.tab, remote: .copy))] {
                expectFailure(.invalidRequest, await rig.scoped(request))
            }
            expectFailure(.invalidRequest, await rig.handler.handle(attach))
            expectFailure(.invalidRequest, await rig.handler.handle(detach))
            guard case .browserMedia(let attached) = await rig.person(attach) else {
                Issue.record("attach refused"); return
            }
            #expect(SimulatorWire.isVideoStream(attached.streamID) && attached.epoch == 1)
            #expect(await rig.person(detach) == .accepted)
            let remoteSent = rig.fake.requests(op: BrowserHostOp.remoteInput).count
            #expect(remoteSent == 2, "the tool's remote input never reached the host")
        }
    }

    /// The handler's answer guard with a real open prompt: the viewer's own connection id used by a tool scope, over remote
    /// access, or no connection at all is refused and the prompt stays open; the local viewer's answer then goes through.
    @Test func anOpenPromptIsAnsweredOnlyByTheLocalViewer() async throws {
        try await withRig { rig in
            #expect(await rig.person(.browserReload(rig.target)) == .accepted)
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.ctx, tab: rig.tab.local, data: ["id": "5"]))
            let store = rig.f.store, session = rig.session.id, tab = rig.tab
            #expect(await rig.until { await store.session(session)?.browserTabs?.first { $0.id == tab }?.contextID == 5 })
            let viewer = UUID()
            let attach = Request.browserViewerAttach(BrowserViewerAttachParams(tabID: rig.tab, attached: true))
            #expect(await rig.handler.handle(attach, connection: viewer, isRemote: false) == .accepted)
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.permission, tab: rig.tab.local,
                                           data: ["id": "9", "origin": "o", "kinds": #"["camera"]"#]))
            let service = rig.service
            #expect(await rig.until { await service.nativePendingCount(tab) == 1 })
            let answer = Request.browserNativeAnswer(BrowserNativeAnswerParams(tabID: rig.tab, id: 9, answer: .allow(true)))
            expectFailure(.invalidRequest, await rig.handler.handle(answer, connection: viewer, isRemote: false, scope: rig.scope))
            expectFailure(.invalidRequest, await rig.handler.handle(answer, connection: viewer, isRemote: true))
            expectFailure(.invalidRequest, await rig.handler.handle(answer))
            #expect(await service.nativePendingCount(tab) == 1, "refused answers leave the prompt open")
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty)
            #expect(await rig.handler.handle(answer, connection: viewer, isRemote: false) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).map(\.args) == [["id": "9", "allow": "true"]])
        }
    }

    // MARK: No service

    @Test func withoutAServiceTabRequestsAreUnavailable() async throws {
        let f = try await ManagerFixture.make()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let target = BrowserTabTarget(tabID: BrowserTabID(host: ManagerFixture.host, local: "b"))
        let requests: [Request] = [
            .browserReload(target), .browserBack(target), .browserForward(target), .browserControl(target),
            .browserNavigate(BrowserNavigateParams(tabID: target.tabID, url: "https://a.test/")),
            .browserGeometry(BrowserGeometryParams(tabID: target.tabID, w: 10, h: 10)),
            .browserInput(BrowserInputParams(tabID: target.tabID, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"])),
            .browserZoom(BrowserZoomParams(tabID: target.tabID, level: 0)),
            .browserViewerAttach(BrowserViewerAttachParams(tabID: target.tabID, attached: true)),
            .browserNativeAnswer(BrowserNativeAnswerParams(tabID: target.tabID, id: 1, answer: .index(-1))),
        ]
        for request in requests { expectFailure(.browserUnavailable, await handler.handle(request)) }
        await f.terminals.shutdown()
        f.temp.remove()
    }

    /// Without a browser service `browser.cdp` still tells a person or remote caller it is the agent tools' only.
    @Test func cdpWithoutAServiceIsStillTheAgentsOnly() async throws {
        let f = try await ManagerFixture.make()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let call = Request.browserCdp(BrowserCdpParams(tabID: BrowserTabID(host: ManagerFixture.host, local: "b"), method: "Page.getLayoutMetrics"))
        expectFailure(.invalidRequest, await handler.handle(call))
        expectFailure(.invalidRequest, await handler.handle(call, connection: UUID(), isRemote: true))
        await f.terminals.shutdown()
        f.temp.remove()
    }

    /// A service without a host app (`make(appURL: nil)`, as the test daemon has) answers `browserUnavailable`.
    @Test func aServiceWithoutAHostAppIsUnavailable() async throws {
        let f = try await ManagerFixture.make()
        let service = await BrowserService.make(store: f.store, hub: f.hub, home: f.temp.url, appURL: nil)
        await service.start()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test, browser: service
        )
        let session = try await f.rootSession(named: "mine")
        guard case .browserTab(let tab) = await handler.handle(.browserOpen(BrowserOpenParams(sessionID: session.id, url: "https://a.test/"))) else {
            Issue.record("browser.open failed"); return
        }
        expectFailure(.browserUnavailable, await handler.handle(.browserReload(BrowserTabTarget(tabID: tab))))
        expectFailure(.browserUnavailable, await handler.handle(.browserControl(BrowserTabTarget(tabID: tab))))
        await service.stop()
        await f.terminals.shutdown()
        f.temp.remove()
    }

    // MARK: Daemon wiring

    private final class Seen: Sendable {
        private let value = Mutex<Bool?>(nil)
        var running: Bool? { value.withLock { $0 } }
        func set(_ running: Bool) { value.withLock { $0 = running } }
    }

    /// The daemon's service runs before the server serves and is stopped by `stop`; this test daemon has no host app
    /// next to its binary, so tab requests are `browserUnavailable`.
    @Test func theDaemonStartsTheServiceBeforeServingAndStopsIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry()
        )
        #expect(await daemon.browser.isRunning == false, "not started before `start`")
        let beforeServe = Seen()
        let browser = daemon.browser
        daemon.setStartHookForTesting { step in
            if step == .beforeServe { beforeServe.set(await browser.isRunning) }
        }
        defer { daemon.setStartHookForTesting(nil) }
        try await daemon.start()
        #expect(beforeServe.running == true, "started before serving")
        let target = BrowserTabTarget(tabID: BrowserTabID(host: ManagerFixture.host, local: "b"))
        do {
            try await browser.reload(target, origin: .person)
            Issue.record("expected browserUnavailable")
        } catch let error as ProtocolError {
            #expect(error.code == .browserUnavailable)
        }
        await daemon.stop()
        #expect(await browser.isRunning == false, "stopped by the daemon's stop")
    }

    /// A daemon on another home puts its host's socket and pid file under that home (never `PercolatorHome.root()`), and
    /// its start-time reap reads only that pid file: an orphan recorded there goes, a host recorded elsewhere (as another
    /// home's live host) is left running with its record.
    @Test func aDaemonReapsOnlyTheHostRecordedUnderItsOwnHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let run = paths.root.appending(path: "run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let elsewhere = temp.url.appending(path: "other-home/run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let orphanRig = try UnixSocketHostLauncherTests.Rig()
        defer { orphanRig.remove() }
        let otherRig = try UnixSocketHostLauncherTests.Rig()
        defer { otherRig.remove() }
        let orphan = try orphanRig.process()
        let other = try otherRig.process()
        let orphanPID = try #require(await orphanRig.pid())
        let otherPID = try #require(await otherRig.pid())
        let ownRecord = run.appending(path: BrowserHostReaper.fileName)
        let otherRecord = elsewhere.appending(path: BrowserHostReaper.fileName)
        BrowserHostReaper.record(pid: orphan.pid, to: ownRecord)
        BrowserHostReaper.record(pid: other.pid, to: otherRecord)

        let app = temp.url.appending(path: "Fake.app")
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            browserApp: { app }
        )
        let files = try #require(daemon.browser.hostFiles)
        #expect(files.socket.path == run.appending(path: "browser-host.sock").path)
        #expect(files.pidFile.path == ownRecord.path)
        try await daemon.start()
        #expect(await UnixSocketHostLauncherTests.gone(orphanPID), "this home's orphan was reaped")
        #expect(!FileManager.default.fileExists(atPath: ownRecord.path))
        #expect(UnixSocketHostLauncherTests.alive(otherPID), "another home's host is untouched")
        #expect(FileManager.default.fileExists(atPath: otherRecord.path))
        await daemon.stop()
        _ = await other.terminate(grace: .seconds(1))
    }

    // MARK: CDP (#318)

    /// `browser.cdp` is the agent tools' only: a local person or a remote connection is refused before the service; the
    /// tool scope reaches it as the agent.
    @Test func cdpIsTheAgentsOnly() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            let call = Request.browserCdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))
            expectFailure(.invalidRequest, await rig.person(call))
            expectFailure(.invalidRequest, await rig.handler.handle(call, connection: UUID(), isRemote: true))
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty)
            #expect(await rig.scoped(call) == .browserCdp(BrowserCdpResult(result: .object([:]))))
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "agent")
        }
    }
}
