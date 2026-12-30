import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Answers hello from the store, and every other request with the store's session `s` (an answer carrying a session).
private actor SessionAnswering: RequestHandling {
    let store: StateStore
    init(store: StateStore) { self.store = store }

    func handle(_ request: Request) async -> Response {
        if case .hello = request {
            let state = await store.welcomeState()
            return .welcome(Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"),
                snapshot: state.snapshot, seq: state.seq, epoch: state.epoch
            ))
        }
        guard let session = await store.session(SessionID(host: HostID(rawValue: "t"), local: "s")) else { return .accepted }
        return .session(session)
    }

    func connectionEnded(_ connection: UUID) {}
}

/// `BrowserTab.contextID` (#319) reaches local connections only: remote ones get the welcome, events and answers without it.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteBrowserContextTests {
    static let host = HostID(rawValue: "t")

    func seeded(_ f: RemoteFixture) async throws -> (Session, BrowserTabID) {
        let project = Project(id: ProjectID(host: Self.host, local: "p"), name: "p", path: f.temp.url.path, isGitRepository: false)
        _ = try await f.store.addProject(at: project.path) { project }
        let session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
        try await f.store.insert(session)
        let tab = try await f.store.openBrowserTab(url: "https://a.test/", region: .side, in: session.id, newID: BrowserTabID(host: Self.host, local: "b"))
        await f.store.setBrowserLive(tab) { $0.contextID = 7; $0.loading = true }
        return (session, tab)
    }

    /// A local peer that has not said hello yet.
    func localPeer(_ f: RemoteFixture) -> Peer {
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served)
        return Peer(client)
    }

    @Test func aRemoteWelcomeAndTabStateCarryNoContextIDALocalOneDoes() async throws {
        let f = try await RemoteFixture()
        let (session, tab) = try await seeded(f)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        guard case .welcome(let remoteWelcome) = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("no remote welcome"); await f.finish(); return
        }
        let local = localPeer(f)
        guard case .welcome(let localWelcome) = try await local.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("no local welcome"); await f.finish(); return
        }
        #expect(remoteWelcome.snapshot.sessions.first?.browserTabs?.first?.contextID == nil)
        #expect(remoteWelcome.snapshot.sessions.first?.browserTabs?.first?.loading == true)
        #expect(localWelcome.snapshot.sessions.first?.browserTabs?.first?.contextID == 7)

        await f.store.setBrowserLive(tab) { $0.contextID = 8 }
        guard case .browserTabState(let remoteState) = try await remote.event(includingDevices: false),
              case .browserTabState(let localState) = try await local.event(includingDevices: false) else {
            Issue.record("expected browser.tabState on both"); await f.finish(); return
        }
        #expect(remoteState.sessionID == session.id && remoteState.tab.contextID == nil && remoteState.tab.loading == true)
        #expect(localState.tab.contextID == 8)

        // A session.upserted (a title commit) too.
        try await f.store.updateBrowserTab(BrowserTabs.Update(tabID: tab, url: "https://a.test/", title: "T"))
        guard case .sessionUpserted(let upserted) = try await remote.event(includingDevices: false),
              case .sessionUpserted(let localUpserted) = try await local.event(includingDevices: false) else {
            Issue.record("expected session.upserted on both"); await f.finish(); return
        }
        #expect(upserted.browserTabs?.first?.title == "T" && upserted.browserTabs?.first?.contextID == nil)
        #expect(localUpserted.browserTabs?.first?.contextID == 8)
        await f.finish()
    }

    /// The request path (answers, not the welcome): a remote answer carrying a session has no `contextID`, a local one does.
    @Test func aRemoteAnswerCarryingASessionHasNoContextID() async throws {
        let store = StateStoreBox()
        let f = try await RemoteFixture(serverHandler: store.handler)
        await store.set(f.store)
        _ = try await seeded(f)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = localPeer(f)
        try await local.hello()
        guard case .session(let remoteSession) = try await remote.request(.remoteStatus),
              case .session(let localSession) = try await local.request(.remoteStatus) else {
            Issue.record("expected session answers"); await f.finish(); return
        }
        #expect(remoteSession.browserTabs?.first?.contextID == nil && remoteSession.browserTabs?.first?.loading == true)
        #expect(localSession.browserTabs?.first?.contextID == 7)
        await f.finish()
    }

    /// #323: `browser.viewer` is local-only. Published first, then a tab state as a marker: the remote's next event is
    /// the marker, the local one gets the viewer event first.
    @Test func aRemoteConnectionNeverGetsViewerEvents() async throws {
        let f = try await RemoteFixture()
        let (session, tab) = try await seeded(f)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        guard case .welcome = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("no remote welcome"); await f.finish(); return
        }
        let local = localPeer(f)
        guard case .welcome = try await local.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("no local welcome"); await f.finish(); return
        }
        let viewer = BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(2))
        await f.store.publishNotice(.browserViewer(viewer))
        await f.store.setBrowserLive(tab) { $0.contextID = 9 }
        guard case .browserTabState = try await remote.event(includingDevices: false) else {
            Issue.record("the remote's first event isn't the marker"); await f.finish(); return
        }
        guard case .browserViewer(let seen) = try await local.event(includingDevices: false) else {
            Issue.record("the local connection got no viewer event"); await f.finish(); return
        }
        #expect(seen == viewer)
        await f.finish()
    }

    /// #520: with the person gate on, an unverified local client gets no `contextID` (welcome, events, answers) and no
    /// `browser.viewer` events (it could host the page's pixels or read its prompts without the site gate); the
    /// ticket-verified person does.
    @Test func anUnverifiedLocalClientGetsNoContextIDNorViewerEvents() async throws {
        let ticket = InvitationSecretTests.ticket
        let persons = PersonConnections(verifier: PersonConnectionTests.FakeVerifier([ticket]))
        let box = StateStoreBox()
        let f = try await RemoteFixture(serverHandler: box.handler, persons: persons)
        await box.set(f.store)
        await persons.enforce(approvals: PersonApprovals(publish: { _ in }), paired: { true })
        let (session, tab) = try await seeded(f)
        let person = localPeer(f)
        guard case .welcome(let personWelcome) = try await person.request(.hello(Hello(
            protocolVersion: ProtocolVersion.current, clientKind: .test, personTicket: ticket
        ))) else { Issue.record("no person welcome"); await f.finish(); return }
        let stranger = localPeer(f)
        guard case .welcome(let strangerWelcome) = try await stranger.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("no stranger welcome"); await f.finish(); return
        }
        #expect(personWelcome.snapshot.sessions.first?.browserTabs?.first?.contextID == 7)
        #expect(strangerWelcome.snapshot.sessions.first?.browserTabs?.first?.contextID == nil)
        #expect(strangerWelcome.snapshot.sessions.first?.browserTabs?.first?.loading == true)

        // The viewer event first, then a tab state as the marker: the stranger's next event is the marker.
        await f.store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(2))))
        await f.store.setBrowserLive(tab) { $0.contextID = 8 }
        guard case .browserViewer = try await person.event(includingDevices: false),
              case .browserTabState(let personState) = try await person.event(includingDevices: false) else {
            Issue.record("the person got no viewer event and tab state"); await f.finish(); return
        }
        #expect(personState.tab.contextID == 8)
        guard case .browserTabState(let strangerState) = try await stranger.event(includingDevices: false) else {
            Issue.record("the stranger's first event isn't the marker"); await f.finish(); return
        }
        #expect(strangerState.tab.contextID == nil)

        try await f.store.updateBrowserTab(BrowserTabs.Update(tabID: tab, url: "https://a.test/", title: "T"))
        guard case .sessionUpserted(let personUpserted) = try await person.event(includingDevices: false),
              case .sessionUpserted(let strangerUpserted) = try await stranger.event(includingDevices: false) else {
            Issue.record("expected session.upserted on both"); await f.finish(); return
        }
        #expect(personUpserted.browserTabs?.first?.contextID == 8)
        #expect(strangerUpserted.browserTabs?.first?.contextID == nil)

        guard case .session(let personAnswer) = try await person.request(.remoteStatus),
              case .session(let strangerAnswer) = try await stranger.request(.remoteStatus) else {
            Issue.record("expected session answers"); await f.finish(); return
        }
        #expect(personAnswer.browserTabs?.first?.contextID == 8)
        #expect(strangerAnswer.browserTabs?.first?.contextID == nil)
        await f.finish()
    }

    @Test func viewerEventsAreLocalOnly() {
        let viewer = BrowserViewerEvent(sessionID: SessionID(host: Self.host, local: "s"), tabID: BrowserTabID(host: Self.host, local: "b"), kind: .cursor(0))
        #expect(DaemonServer.isLocalOnly(.browserViewer(viewer)))
        #expect(!DaemonServer.isLocalOnly(.accountsUpdated([])))
    }

    /// The hosts a person allowed are theirs (ADR 0071): their devices see them, a tool doesn't.
    @Test func aToolsPanelViewHasNoImageHosts() {
        let view = PanelView(
            sessionID: SessionID(host: Self.host, local: "s"), tabID: PanelTabID(host: Self.host, local: "p"), running: true, imageHosts: ["a.example"])
        func seen(remote: Bool, scoped: Bool) -> PanelView? {
            guard case .panelView(let view) = DaemonServer.asSeen(.panelView(view), remote: remote, scoped: scoped, deviceID: { nil }) else { return nil }
            return view
        }
        #expect(seen(remote: true, scoped: false) == view)
        let tool = seen(remote: false, scoped: true)
        #expect(tool != nil && tool?.imageHosts == nil && tool?.running == true)
    }

    @Test func answersCarryingASessionAreStrippedForRemote() {
        var session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "s", workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "u", contextID: 3)]
        for response: Response in [.session(session), .sessionCreated(SessionCreated(session: session))] {
            switch DaemonServer.withoutBrowserContext(response) {
            case .session(let stripped):
                #expect(stripped.browserTabs?.first?.contextID == nil)
            case .sessionCreated(let created):
                #expect(created.session.browserTabs?.first?.contextID == nil)
            default: Issue.record("unexpected \(response)")
            }
        }
        let state = BrowserTabState(sessionID: session.id, tab: BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "u", loading: true, contextID: 3))
        #expect(DaemonServer.withoutBrowserContext(Event.browserTabState(state))
            == .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: state.tab.id, url: "u", loading: true))))
    }
}

/// Lets the server's handler reach the fixture's store, which exists only once the fixture is built.
private actor StateStoreBox {
    private var store: StateStore?
    nonisolated var handler: any RequestHandling { Forwarding(box: self) }
    func set(_ store: StateStore) { self.store = store }
    func get() -> StateStore? { store }

    private struct Forwarding: RequestHandling {
        let box: StateStoreBox
        func handle(_ request: Request) async -> Response {
            guard let store = await box.get() else { return .accepted }
            return await SessionAnswering(store: store).handle(request)
        }
        func connectionEnded(_ connection: UUID) {}
    }
}
