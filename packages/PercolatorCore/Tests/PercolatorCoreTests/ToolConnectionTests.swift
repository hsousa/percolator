import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// `.tool` connections end to end: hello validation, the scoped welcome, event filtering, revocation.
@Suite(.timeLimit(.minutes(1))) struct ToolConnectionTests {
    private struct SetupFailed: Error {}

    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let server: DaemonServer
        let socket: URL
        let tokens: ToolTokenRegistry
        let mine: Session
        let other: Session
        /// Set by `rig(browserHost:)` (#318): the daemon's browser over that fake host.
        let browser: BrowserService?

        func scope(of session: Session) throws -> ToolScope {
            ToolScope(sessionID: session.id, agentID: try #require(session.agents.first?.id))
        }

        func teardown() async {
            await server.stop()
            await browser?.stop()
            await f.terminals.shutdown()
            f.temp.remove()
        }
    }

    /// `browserHost`: also run a `BrowserService` over it (default: no browser, browser tab requests `browserUnavailable`);
    /// `agentPacing`: its gap between an agent's CDP calls on a tab (zero: these tests don't pay the real 150 ms; pacing itself
    /// is covered by `BrowserServiceCdpTests` on a `ManualClock`).
    /// `files`: a real `FileService` (read scope = the session's agents' touched paths, home in the fixture's temp dir), so
    /// `preview.open` works (#478) and the server holds editor buffers (#1174); without it previews are unavailable.
    /// `panelData`: run panels (#1426) from the fixture's host panels folder with `PanelFake` writing there; nil: none run.
    static func rig(
        browserHost: FakeBrowserHost? = nil, agentPacing: Duration = .zero, files: Bool = false, recordConversations: Bool = false,
        panelData: URL? = nil
    ) async throws -> Rig {
        let f = try await ManagerFixture.make(recordConversations: recordConversations)
        let agents = f.agents
        let fileService = files ? FileService(
            store: f.store, clock: ManualClock(), hub: f.hub, touched: { await agents.touchedPaths(in: $0) }, home: f.temp.url.path,
            followers: FileFollowers(watching: FakeWatching(), clock: ManualClock())
        ) : nil
        var browser: BrowserService?
        if let browserHost {
            let client = BrowserHostClient(launcher: browserHost, bundledBuild: "build-1", restartDelay: .milliseconds(10))
            let service = BrowserService(store: f.store, hub: f.hub, client: client, agentPacing: agentPacing)
            await service.start()
            browser = service
        }
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, files: fileService, hostID: ManagerFixture.host,
            gate: .test, browser: browser, panels: panelData.map { data in
                PanelService(
                    store: f.store, catalog: PanelCatalog(bundled: nil, host: f.paths.panels), origins: f.paths.panelOrigins,
                    runner: PanelRunner(environment: PanelFake.environment(data)), hostID: ManagerFixture.host, watching: FakeWatching())
            }
        )
        let mine = try await f.rootSession(named: "mine")
        let other = try await f.rootSession(named: "other")
        let socket = f.temp.url.appending(path: "d.sock")
        let tokens = ToolTokenRegistry()
        let server = DaemonServer(
            socketPath: socket, handler: handler, hub: f.hub, terminals: f.terminals, files: fileService, gate: .test, toolTokens: tokens
        )
        try await server.start()
        return Rig(f: f, handler: handler, server: server, socket: socket, tokens: tokens, mine: mine, other: other, browser: browser)
    }

    /// A client that has sent `hello` with `kind`/`token` and the response it got.
    static func hello(_ rig: Rig, kind: ClientKind, token: String?) async throws -> (DaemonClient, Response) {
        let transport = try await SocketTransport.connect(unixPath: rig.socket.path)
        let client = await DaemonClient.open(transport: transport)
        let response = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: kind, token: token)))
        return (client, response)
    }

    private func expectRefused(_ response: Response, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .failure = response else {
            Issue.record("expected a refused hello, got \(response)", sourceLocation: sourceLocation)
            return
        }
    }

    /// True once a request on `client` throws (the daemon closed the connection).
    private func closes(_ client: DaemonClient) async -> Bool {
        await waitFor {
            do { _ = try await client.request(.remoteStatus) } catch { return true }
            return false
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aValidTokenIsWelcomedWithOnlyItsSession() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await Self.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome(let welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(welcome.snapshot.sessions.map(\.id) == [rig.mine.id])
        #expect(welcome.snapshot.projects.isEmpty)
        #expect(welcome.snapshot.accounts.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func badHellosAreRefusedAndClosed() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let cases: [(ClientKind, String?)] = [(.tool, "not-a-token"), (.tool, ""), (.tool, nil), (.mac, token), (.cli, token), (.test, "x")]
        for (kind, sent) in cases {
            let (client, response) = try await Self.hello(rig, kind: kind, token: sent)
            expectRefused(response)
            #expect(await closes(client), "\(kind) \(sent ?? "nil")")
            await client.close()
        }
        // An ordinary hello without a token is still welcomed.
        let (client, response) = try await Self.hello(rig, kind: .mac, token: nil)
        defer { Task { await client.close() } }
        guard case .welcome(let welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(Set(welcome.snapshot.sessions.map(\.id)).isSuperset(of: [rig.mine.id, rig.other.id]))
    }

    @Test(.timeLimit(.minutes(1)))
    func scopedRequestsAreRoutedWithTheScope() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        let (client, response) = try await Self.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        guard case .browserTab = try await client.request(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: ""))) else {
            Issue.record("expected own browser.open to pass"); return
        }
        // Server-handled and handler-routed requests alike are denied.
        for request: Request in [
            .browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "")), .agentSubscribe(AgentTarget(agentID: scope.agentID)),
            .terminalSubscribe(TerminalSubscribeParams(terminalID: TerminalID(host: ManagerFixture.host, local: "t"), streamID: 1)),
            .diffSubscribe(DiffSubscribeParams(sessionID: rig.mine.id)), .sub(.session(rig.other.id)), .slotsSubscribe,
            .daemonShutdown(DaemonShutdownParams(restart: false)), .accountList, .pushUnregister, .pushTest(PushTestParams()),
            .clientActivity(ClientActivityParams(state: .active)),
            .pushRegister(PushRegisterParams(relay: PushRelay.defaultOrigin, id: "i", key: Data(count: 32).base64EncodedString(), kinds: [])),
        ] {
            guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request.method) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(request.method): \(error.message)")
        }
        #expect(await rig.f.store.session(rig.other.id)?.browserTabs == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func revokingTheTokenEndsTheConnection() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        let (client, response) = try await Self.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        await rig.tokens.revoke(agent: scope.agentID)
        let next = try? await client.request(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "")))
        if case .browserTab = next { Issue.record("a revoked token's request passed") }
        #expect(await closes(client))
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func revokingTheTokenClosesAnEventOnlyConnection() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        let (client, response) = try await Self.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        await rig.tokens.revoke(agent: scope.agentID)
        // No request is sent: the event path alone must notice the revocation.
        var upserted = rig.mine
        upserted.name = "renamed after revoke"
        rig.f.hub.publish(.sessionUpserted(upserted))
        var delivered = false
        for await sequenced in client.events {
            if case .sessionUpserted = sequenced.event { delivered = true }
        }
        #expect(!delivered, "an upsert reached a revoked connection")
        #expect(await closes(client))
    }

    @Test(.timeLimit(.minutes(1)))
    func aToolHelloOverRemoteAccessIsRefused() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        for connection in [ConnectionKind.remote(source: "203.0.113.7"), .local] {
            let scope = try? await ToolScope.forHello(.tool, token: token, connection: connection, tokens: rig.tokens)
            #expect((scope != nil) == !connection.isRemote, "\(connection)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aToolHelloVersionMismatchLeaksNoLiveWork() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let transport = try await SocketTransport.connect(unixPath: rig.socket.path)
        let client = await DaemonClient.open(transport: transport)
        defer { Task { await client.close() } }
        let response = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current + 1, clientKind: .tool, token: token)))
        guard case .failure(let error) = response else { Issue.record("expected a mismatch, got \(response)"); return }
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch?.busyAgents == nil)
        #expect(error.mismatch?.backgroundTasks == nil)
        #expect(error.mismatch?.runningTerminals == nil)
    }

    /// Reads `client`'s events up to the first session upsert that has browser tabs; records an issue for any event on
    /// the way that isn't an upsert of `session`.
    static func firstTabbedSession(of client: DaemonClient, expecting session: SessionID) async -> Session? {
        for await sequenced in client.events {
            guard case .sessionUpserted(let seen) = sequenced.event, seen.id == session else {
                Issue.record("leaked event \(sequenced.event.name) to the scope of \(session)")
                continue
            }
            if seen.browserTabs != nil { return seen }
        }
        return nil
    }

    @Test(.timeLimit(.minutes(1)))
    func scopedConnectionsSeeOnlyTheirOwnSessionsEvents() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        let (mineClient, mineHello) = try await Self.hello(rig, kind: .tool, token: await rig.tokens.mint(scope: try rig.scope(of: rig.mine)))
        let (otherClient, otherHello) = try await Self.hello(rig, kind: .tool, token: await rig.tokens.mint(scope: try rig.scope(of: rig.other)))
        defer { Task { await mineClient.close(); await otherClient.close() } }
        guard case .welcome = mineHello, case .welcome = otherHello else { Issue.record("expected welcomes"); return }
        // Unrelated host events first, then each session's tab: each client's first event must be its own session's.
        rig.f.hub.publish(.accountsUpdated([]))
        rig.f.hub.publish(.remoteStatusUpdated(RemoteStatus(enabled: false, listening: [], connections: 0, invitationOnly: false)))
        guard case .browserTab(let otherTab) = try await otherClient.request(.browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "http://localhost:2/"))),
              case .browserTab(let mineTab) = try await mineClient.request(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:1/"))) else {
            throw SetupFailed()
        }
        #expect(await Self.firstTabbedSession(of: mineClient, expecting: rig.mine.id)?.browserTabs?.map(\.id) == [mineTab])
        #expect(await Self.firstTabbedSession(of: otherClient, expecting: rig.other.id)?.browserTabs?.map(\.id) == [otherTab])
        // Neither can close the other's tab.
        guard case .failure = try await mineClient.request(.layoutApply(LayoutApplyParams(sessionID: rig.other.id, ops: [.closeTab(.browser(otherTab))]))),
              case .failure = try await mineClient.request(.layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(otherTab))]))) else {
            Issue.record("closed another session's tab"); return
        }
        #expect(await rig.f.store.session(rig.other.id)?.browserTabs?.map(\.id) == [otherTab])
    }

    /// ADR 0022 (#929): a tool's `browser.open` `path` opens the file as a `file://` page tab (any file the user can read,
    /// not only the read scope), as the person's does; `path` with an address, a missing file or a folder is refused.
    @Test(.timeLimit(.minutes(1)))
    func browserOpenWithAPathOpensALocalFilePageForAToolAndThePerson() async throws {
        let rig = try await Self.rig(files: true)
        defer { Task { await rig.teardown() } }
        let outside = try TempDir()
        defer { outside.remove() }
        let page = outside.url.appending(path: "index.html")
        try Data("<p>mock</p>".utf8).write(to: page)
        let pagePath = page.path(percentEncoded: false)
        let (client, hello) = try await Self.hello(rig, kind: .tool, token: await rig.tokens.mint(scope: try rig.scope(of: rig.mine)))
        defer { Task { await client.close() } }
        guard case .welcome = hello,
              case .browserTab(let tab) = try await client.request(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "", path: pagePath))) else {
            throw SetupFailed()
        }
        let fileURL = URL(filePath: pagePath).absoluteString
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.first { $0.id == tab }?.url == fileURL)
        guard case .browserTab(let personTab) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "", path: pagePath))) else {
            throw SetupFailed()
        }
        #expect(await rig.f.store.session(rig.other.id)?.browserTabs?.first { $0.id == personTab }?.url == fileURL)
        let refused: [BrowserOpenParams] = [
            BrowserOpenParams(sessionID: rig.mine.id, url: "https://example.com/", path: pagePath),
            BrowserOpenParams(sessionID: rig.mine.id, url: "", path: outside.url.appending(path: "gone.html").path(percentEncoded: false)),
            BrowserOpenParams(sessionID: rig.mine.id, url: "", path: outside.url.path(percentEncoded: false)),
        ]
        var codes: [ProtocolError.Code] = []
        for params in refused {
            guard case .failure(let error) = try await client.request(.browserOpen(params)) else { Issue.record("opened \(params)"); continue }
            codes.append(error.code)
        }
        #expect(codes == [.invalidRequest, .notFound, .invalidRequest])
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.count == 1)
    }

    /// #319: a tool sees its own session's tab state, never another session's, and never a `contextID` (welcome, tab
    /// state, session upsert).
    @Test(.timeLimit(.minutes(1)))
    func aToolGetsItsOwnTabStateWithoutTheContextID() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        guard case .browserTab(let mine) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:1/"))),
              case .browserTab(let theirs) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.other.id, url: "http://localhost:2/"))) else {
            throw SetupFailed()
        }
        await rig.f.store.setBrowserLive(mine) { $0.contextID = 5 }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await Self.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome(let welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(welcome.snapshot.sessions.first?.browserTabs?.first?.contextID == nil)
        await rig.f.store.setBrowserLive(theirs) { $0.contextID = 6 }
        await rig.f.store.setBrowserLive(mine) { $0.contextID = 9; $0.loading = true }
        var events = client.events.makeAsyncIterator()
        // Bounded: past the deadline the client closes, its events end and the wait returns nil (a clear failure).
        let state: BrowserTabState? = await withDeadline("the tool's browser.tabState", limit: .seconds(20), { () -> BrowserTabState? in
            while let sequenced = await events.next() {
                if case .browserTabState(let state) = sequenced.event { return state }
            }
            return nil
        }, unpark: { await client.close() })
        let seen = try #require(state, "no browser.tabState reached the tool")
        #expect(seen.sessionID == rig.mine.id)
        #expect(seen.tab.id == mine && seen.tab.contextID == nil && seen.tab.loading == true)
        try await rig.f.store.updateBrowserTab(BrowserTabs.Update(tabID: mine, url: "http://localhost:1/", title: "T"))
        let upserted: Session? = await withDeadline("the tool's session.upserted", limit: .seconds(20), { () -> Session? in
            while let sequenced = await events.next() {
                if case .sessionUpserted(let session) = sequenced.event { return session }
            }
            return nil
        }, unpark: { await client.close() })
        let session = try #require(upserted, "no session.upserted reached the tool")
        #expect(session.id == rig.mine.id)
        #expect(session.browserTabs?.first?.title == "T" && session.browserTabs?.first?.contextID == nil)
    }

    /// #323: a tool never gets `browser.viewer`, not even for its own session's tab (the marker after it arrives first).
    @Test(.timeLimit(.minutes(1)))
    func aToolNeverGetsViewerEvents() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        guard case .browserTab(let mine) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:1/"))) else {
            throw SetupFailed()
        }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await Self.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        await rig.f.store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: rig.mine.id, tabID: mine, kind: .cursor(2))))
        await rig.f.store.setBrowserLive(mine) { $0.loading = true }
        var events = client.events.makeAsyncIterator()
        let first: Event? = await withDeadline("the tool's first event", limit: .seconds(20), { () -> Event? in
            await events.next()?.event
        }, unpark: { await client.close() })
        guard case .browserTabState? = first else { Issue.record("expected the marker first, got \(String(describing: first))"); return }
    }

    /// #319: a scoped connection's `.session` answer (its `layout.apply` closing one of its tabs) comes through the real
    /// read loop without the other tab's `contextID`.
    @Test(.timeLimit(.minutes(1)))
    func aToolsSessionAnswerCarriesNoContextID() async throws {
        let rig = try await Self.rig()
        defer { Task { await rig.teardown() } }
        guard case .browserTab(let closing) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:1/"))),
              case .browserTab(let kept) = await rig.handler.handle(.browserOpen(BrowserOpenParams(sessionID: rig.mine.id, url: "http://localhost:2/"))) else {
            throw SetupFailed()
        }
        await rig.f.store.setBrowserLive(kept) { $0.contextID = 7 }
        let (client, response) = try await Self.hello(rig, kind: .tool, token: await rig.tokens.mint(scope: try rig.scope(of: rig.mine)))
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        let answer = try await client.request(.layoutApply(LayoutApplyParams(sessionID: rig.mine.id, ops: [.closeTab(.browser(closing))])))
        guard case .session(let session) = answer else { Issue.record("expected a session, got \(answer)"); return }
        #expect(session.browserTabs?.map(\.id) == [kept])
        #expect(session.browserTabs?.first?.contextID == nil, "the answer is stripped")
        #expect(await rig.f.store.session(rig.mine.id)?.browserTabs?.first?.contextID == 7, "the store keeps it")
    }
}
