import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Resolves agents and terminals to sessions from fixed tables.
struct FakeSessions: SessionResolving {
    var agents: [AgentID: SessionID] = [:]
    var terminals: [TerminalID: SessionID] = [:]
    var browserTabs: [BrowserTabID: SessionID] = [:]
    func sessionID(forAgent agent: AgentID) async -> SessionID? { agents[agent] }
    func sessionID(forTerminal terminal: TerminalID) async -> SessionID? { terminals[terminal] }
    func sessionID(forBrowserTab tab: BrowserTabID) async -> SessionID? { browserTabs[tab] }
}

/// Attaches any terminal listed in `known`; counts attaches and detaches.
actor FakeTerminals: TerminalAttaching {
    private let known: Set<TerminalID>
    private(set) var attached = 0
    private(set) var detached = 0

    init(known: Set<TerminalID>) { self.known = known }

    func startAttach(_ id: TerminalID, answersQueries: Bool) async throws -> TerminalAttachment {
        guard known.contains(id) else { throw ProtocolError(code: .notFound, message: "No such terminal \(id)") }
        attached += 1
        let info = TerminalInfo(id: id, name: "t", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
        return TerminalAttachment(
            info: info, cols: 80, rows: 24, replayStart: 0, replay: Data(), replayEnd: 0, liveStart: 0, snapshot: false,
            subscriber: TerminalSubscriber(start: 0, limit: 1024), detach: { [weak self] in Task { await self?.didDetach() } }
        )
    }

    func write(_ bytes: Data, to id: TerminalID, by typist: Typist) async -> Bool { true }

    private func didDetach() { detached += 1 }
}

/// Topic subscriptions (#156): a remote connection gets per-session streams only for sessions it subscribed to.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteTopicTests {
    static let host = HostID(rawValue: "t")
    static let sessionA = SessionID(host: host, local: "a")
    static let sessionB = SessionID(host: host, local: "b")
    static let agentA = AgentID(host: host, local: "agent-a")
    static let agentB = AgentID(host: host, local: "agent-b")
    static let terminalA = TerminalID(host: host, local: "term-a")
    static let ghost = AgentID(host: host, local: "ghost")

    struct Rig {
        let f: RemoteFixture
        let conversations: ScriptedConversations
        let diffs: HeldDiffs
        let files: HeldFiles
        let ports: HeldPorts
        let terminals: FakeTerminals

        static func make(resolver: Bool = true) async throws -> Rig {
            let conversations = ScriptedConversations()
            let diffs = HeldDiffs()
            let files = HeldFiles()
            let ports = HeldPorts()
            let terminals = FakeTerminals(known: [terminalA])
            let sessions = FakeSessions(agents: [agentA: sessionA, agentB: sessionB], terminals: [terminalA: sessionA])
            let f = try await RemoteFixture(
                conversations: conversations, terminals: terminals, diffs: diffs, files: files, ports: ports,
                sessions: resolver ? sessions : nil
            )
            return Rig(f: f, conversations: conversations, diffs: diffs, files: files, ports: ports, terminals: terminals)
        }

        /// A paired remote device that said hello.
        func remote(key: Curve25519.KeyAgreement.PrivateKey = .init(), source: String = "10.0.0.1") async throws -> Peer {
            if await f.devices.device(forKey: key.publicKey.rawRepresentation) == nil { try await f.pair(key) }
            let (peer, _, _) = try await f.remoteClient(key: key, source: source)
            try await peer.hello()
            return peer
        }

        /// Queues a stream for the next agent subscribe and returns its feed.
        func queueAgent(_ agent: AgentID) async -> AsyncStream<AgentStreamEvent>.Continuation {
            let (stream, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
            await conversations.enqueue(.stream(ConversationSnapshot(agentID: agent, conversation: Conversation(), seq: 0), stream))
            return feed
        }
    }

    /// A topic refusal says `notSubscribed` (#226: a client re-joins on it); a daemon that can't resolve topics at all
    /// says `invalidRequest` (nothing to re-join).
    private func expectRefused(
        _ response: Response, code: ProtocolError.Code = .notSubscribed, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard case .failure(let error) = response else { Issue.record("expected failure, got \(response)", sourceLocation: sourceLocation); return }
        #expect(error.code == code, sourceLocation: sourceLocation)
        #expect(error.message.contains("session:"), sourceLocation: sourceLocation)
    }

    @Test func aRemoteSubscribeWithoutTheTopicIsRefusedForAgentTerminalAndDiff() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        _ = await rig.queueAgent(Self.agentA)

        expectRefused(try await peer.request(.agentSubscribe(AgentTarget(agentID: Self.agentA))))
        expectRefused(try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminalA, streamID: 1))))
        expectRefused(try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))))
        expectRefused(try await peer.request(.filesSubscribe(SessionTarget(sessionID: Self.sessionA))))
        expectRefused(try await peer.request(.filesWatch(FilePathParams(sessionID: Self.sessionA, path: "a.md"))))
        expectRefused(try await peer.request(.previewOpen(PreviewOpenParams(sessionID: Self.sessionA, path: "a.md"))))
        // #1416: and every panel request.
        let panel = PanelTabID(host: Self.sessionA.host, local: "pn")
        expectRefused(try await peer.request(.panelOpen(PanelOpenParams(sessionID: Self.sessionA, panel: "prs"))))
        expectRefused(try await peer.request(.panelSetState(PanelSetStateParams(sessionID: Self.sessionA, tabID: panel, state: [:]))))
        expectRefused(try await peer.request(.panelView(PanelTabTarget(sessionID: Self.sessionA, tabID: panel))))
        expectRefused(try await peer.request(.panelAct(PanelActParams(sessionID: Self.sessionA, tabID: panel, input: .detail(row: "r")))))
        expectRefused(try await peer.request(.panelTrust(PanelTrustParams(sessionID: Self.sessionA, panel: "prs", hash: "h"))))
        expectRefused(try await peer.request(.panelRefresh(PanelTabTarget(sessionID: Self.sessionA, tabID: panel))))
        expectRefused(try await peer.request(.diffBlob(DiffBlobParams(sessionID: Self.sessionA, path: "a.png", side: .base))))
        expectRefused(try await peer.request(.diffCommit(DiffCommitParams(sessionID: Self.sessionA, sha: String(repeating: "a", count: 40)))))
        expectRefused(try await peer.request(.diffFile(DiffFileParams(sessionID: Self.sessionA, path: "a", commit: String(repeating: "a", count: 40)))))
        expectRefused(try await peer.request(.portsSubscribe(SessionTarget(sessionID: Self.sessionA))))
        // #1168: editing a session's files needs its topic too.
        expectRefused(try await peer.request(.editorOpen(EditorOpenParams(sessionID: Self.sessionA, path: "a.md"))))
        expectRefused(try await peer.request(.editorEdit(EditorEditParams(sessionID: Self.sessionA, bufferID: "b", epoch: "e", baseRevision: 0, ops: []))))
        expectRefused(try await peer.request(.editorSaveCopy(EditorSaveCopyParams(sessionID: Self.sessionA, bufferID: "b", path: "c.md"))))
        expectRefused(try await peer.request(.editorSelect(EditorSelectParams(sessionID: Self.sessionA, bufferID: "b", epoch: "e", revision: 0, location: 0, length: 0))))
        #expect(await rig.files.watches == 0)
        #expect(await rig.conversations.calls == 0)
        #expect(await rig.terminals.attached == 0)
        #expect(await rig.diffs.calls == 0)
        #expect(await rig.files.calls == 0)
        #expect(await rig.ports.calls == 0)
        await rig.f.finish()
    }

    @Test func withTheTopicAllThreeStreamsFlowForThatSessionOnly() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        let feed = await rig.queueAgent(Self.agentA)

        #expect(try await peer.request(.sub(.session(Self.sessionA))) == .accepted)
        guard case .conversation = try await peer.request(.agentSubscribe(AgentTarget(agentID: Self.agentA))) else {
            Issue.record("expected conversation"); return
        }
        feed.yield(AgentStreamEvent(agentID: Self.agentA, seq: 1, event: .streamDropped(StreamDrop(reason: "x"))))
        guard case .stream(let event)? = await peer.next() else { Issue.record("expected stream event"); return }
        #expect(event.agentID == Self.agentA)
        guard case .terminalStream = try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminalA, streamID: 1))) else {
            Issue.record("expected terminalStream"); return
        }
        guard case .diffSummary = try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))) else {
            Issue.record("expected diffSummary"); return
        }
        #expect(try await peer.request(.filesSubscribe(SessionTarget(sessionID: Self.sessionA))) == .accepted)
        await rig.files.push(FilesChanged(sessionID: Self.sessionA, dirs: ["Sources"]))
        guard case .filesChanged(let change)? = await peer.next() else { Issue.record("expected a files push"); return }
        #expect(change.dirs == ["Sources"])
        // #475: past the topic gate, `preview.open` reaches the rig's handler.
        if case .failure(let previewError) = try await peer.request(.previewOpen(PreviewOpenParams(sessionID: Self.sessionA, path: "a.md"))) {
            #expect(previewError.code != .notSubscribed)
        }
        // #1416: past the topic gate, panel requests reach the rig's handler.
        if case .failure(let panelError) = try await peer.request(.panelView(PanelTabTarget(sessionID: Self.sessionA, tabID: PanelTabID(host: Self.sessionA.host, local: "pn")))) {
            #expect(panelError.code != .notSubscribed)
        }
        // #1153: past the topic gate, `diff.blob` reaches the rig's handler.
        if case .failure(let blobError) = try await peer.request(.diffBlob(DiffBlobParams(sessionID: Self.sessionA, path: "a.png", side: .current))) {
            #expect(blobError.code != .notSubscribed)
        }
        // #1154: and so does `diff.commit`.
        if case .failure(let commitError) = try await peer.request(.diffCommit(DiffCommitParams(sessionID: Self.sessionA, sha: String(repeating: "a", count: 40)))) {
            #expect(commitError.code != .notSubscribed)
        }
        #expect(try await peer.request(.filesWatch(FilePathParams(sessionID: Self.sessionA, path: "/tmp/a.md"))) == .accepted)
        await rig.files.change("/tmp/a.md", .deleted)
        guard case .fileChanged(let fileChange)? = await peer.next() else { Issue.record("expected a file push"); return }
        #expect(fileChange == FileChanged(sessionID: Self.sessionA, path: "/tmp/a.md", change: .deleted))
        #expect(try await peer.request(.portsSubscribe(SessionTarget(sessionID: Self.sessionA))) == .accepted)
        guard case .ports(let ports)? = await peer.next() else { Issue.record("expected a ports snapshot"); return }
        #expect(ports.sessionID == Self.sessionA)
        // Another session stays closed.
        expectRefused(try await peer.request(.agentSubscribe(AgentTarget(agentID: Self.agentB))))
        expectRefused(try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionB))))
        expectRefused(try await peer.request(.diffBlob(DiffBlobParams(sessionID: Self.sessionB, path: "a.png", side: .base))))
        expectRefused(try await peer.request(.diffCommit(DiffCommitParams(sessionID: Self.sessionB, sha: String(repeating: "a", count: 40)))))
        expectRefused(try await peer.request(.filesSubscribe(SessionTarget(sessionID: Self.sessionB))))
        expectRefused(try await peer.request(.portsSubscribe(SessionTarget(sessionID: Self.sessionB))))
        await rig.f.finish()
    }

    @Test func unsubStopsTheSessionsStreamsAndNothingFollowsTheAnswer() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        let feed = await rig.queueAgent(Self.agentA)
        _ = try await peer.request(.sub(.session(Self.sessionA)))
        _ = try await peer.request(.agentSubscribe(AgentTarget(agentID: Self.agentA)))
        _ = try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminalA, streamID: 1)))
        _ = try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA)))
        _ = try await peer.request(.filesSubscribe(SessionTarget(sessionID: Self.sessionA)))
        #expect(try await peer.request(.filesWatch(FilePathParams(sessionID: Self.sessionA, path: "a.md"))) == .accepted)
        _ = try await peer.request(.portsSubscribe(SessionTarget(sessionID: Self.sessionA)))
        guard case .ports? = await peer.next() else { Issue.record("expected a ports snapshot"); return }

        #expect(try await peer.request(.unsub(.session(Self.sessionA))) == .accepted)
        #expect(await pollUntil { await rig.terminals.detached == 1 })
        #expect(await pollUntil { await rig.diffs.ended == 1 })
        #expect(await pollUntil { await rig.files.ended == 1 })
        #expect(await pollUntil { await rig.files.watchesEnded == 1 })
        await rig.files.change("a.md", .modified)
        #expect(await pollUntil { await rig.ports.allReleased })
        feed.yield(AgentStreamEvent(agentID: Self.agentA, seq: 2, event: .streamDropped(StreamDrop(reason: "late"))))
        await rig.diffs.push(HeldDiffs.summary(Self.sessionA, revision: 5))
        await rig.files.push(FilesChanged(sessionID: Self.sessionA, dirs: [""]))
        await rig.ports.push(PortsSnapshot(sessionID: Self.sessionA, servers: [HeldPorts.server(port: 3000)]))
        // The next envelope is the answer to a later request: no stream push slipped in after the unsub's answer.
        let id = try await peer.send(.deviceList)
        guard case .response(let answered, _)? = await peer.next() else { Issue.record("expected the next envelope to be the answer"); return }
        #expect(answered == id)
        // And the topic is gone: subscribing is refused again.
        expectRefused(try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))))
        expectRefused(try await peer.request(.filesSubscribe(SessionTarget(sessionID: Self.sessionA))))
        expectRefused(try await peer.request(.filesWatch(FilePathParams(sessionID: Self.sessionA, path: "a.md"))))
        expectRefused(try await peer.request(.portsSubscribe(SessionTarget(sessionID: Self.sessionA))))
        await rig.f.finish()
    }

    @Test func subAndUnsubAreIdempotent() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        let topic = Topic.session(Self.sessionA)
        #expect(try await peer.request(.unsub(topic)) == .accepted) // never subscribed
        #expect(try await peer.request(.sub(topic)) == .accepted)
        #expect(try await peer.request(.sub(topic)) == .accepted)
        guard case .diffSummary = try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))) else {
            Issue.record("expected diffSummary"); return
        }
        #expect(try await peer.request(.unsub(topic)) == .accepted)
        #expect(try await peer.request(.unsub(topic)) == .accepted)
        expectRefused(try await peer.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))))
        await rig.f.finish()
    }

    @Test func topicsBelongToTheirConnectionAndDieWithIt() async throws {
        let rig = try await Rig.make()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let first = try await rig.remote(key: key)
        let other = try await rig.remote(source: "10.0.0.2")
        #expect(try await first.request(.sub(.session(Self.sessionA))) == .accepted)
        expectRefused(try await other.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))))

        // The same device reconnecting starts with no topics until it re-sends them.
        first.transport.cancel()
        #expect(await pollUntil { rig.f.server.connectionCount == 1 })
        let again = try await rig.remote(key: key)
        expectRefused(try await again.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))))
        #expect(try await again.request(.sub(.session(Self.sessionA))) == .accepted)
        guard case .diffSummary = try await again.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionA))) else {
            Issue.record("expected diffSummary"); return
        }
        await rig.f.finish()
    }

    /// #1416: a panel's view is a per-session stream, so a remote connection gets it only under the session's topic.
    @Test func aRemoteGetsPanelViewsOnlyForItsTopics() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        #expect(try await peer.request(.sub(.session(Self.sessionB))) == .accepted)
        let unsubscribed = PanelView(sessionID: Self.sessionA, tabID: PanelTabID(host: Self.host, local: "pa"), running: true)
        let subscribed = PanelView(sessionID: Self.sessionB, tabID: PanelTabID(host: Self.host, local: "pb"), running: true)
        rig.f.hub.publish(.panelView(unsubscribed))
        rig.f.hub.publish(.panelView(subscribed))
        guard case .event(let first)? = await peer.next() else { Issue.record("expected an event"); return }
        #expect(first.event == .panelView(subscribed))
        await rig.f.finish()
    }

    @Test func anUnresolvableAgentFallsThroughToNotFound() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        guard case .failure(let error) = try await peer.request(.agentSubscribe(AgentTarget(agentID: Self.ghost))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .notFound)
        #expect(await rig.conversations.calls == 1)
        await rig.f.finish()
    }

    @Test func aRemoteWithoutAResolverFailsClosed() async throws {
        let rig = try await Rig.make(resolver: false)
        let peer = try await rig.remote()
        #expect(try await peer.request(.sub(.session(Self.sessionA))) == .accepted)
        expectRefused(try await peer.request(.agentSubscribe(AgentTarget(agentID: Self.agentA))), code: .invalidRequest)
        expectRefused(
            try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminalA, streamID: 1))), code: .invalidRequest
        )
        #expect(await rig.conversations.calls == 0)
        #expect(await rig.terminals.attached == 0)
        await rig.f.finish()
    }

    @Test func localConnectionsNeedNoTopicAndSubUnsubChangeNothing() async throws {
        let rig = try await Rig.make()
        let local = try await rig.f.local()
        let feed = await rig.queueAgent(Self.agentA)

        guard case .conversation = try await local.request(.agentSubscribe(AgentTarget(agentID: Self.agentA))) else {
            Issue.record("expected conversation"); return
        }
        guard case .diffSummary = try await local.request(.diffSubscribe(DiffSubscribeParams(sessionID: Self.sessionB))) else {
            Issue.record("expected diffSummary"); return
        }
        #expect(try await local.request(.sub(.session(Self.sessionA))) == .accepted)
        #expect(try await local.request(.unsub(.session(Self.sessionA))) == .accepted)
        // The unsub did not stop the local stream.
        feed.yield(AgentStreamEvent(agentID: Self.agentA, seq: 1, event: .streamDropped(StreamDrop(reason: "x"))))
        guard case .stream? = await local.next() else { Issue.record("expected the local stream to continue"); return }
        #expect(await rig.diffs.ended == 0)
        await rig.f.finish()
    }

    @Test func hostLevelEventsReachARemoteWithoutAnyTopic() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.remote()
        await rig.f.store.publishNotice(.accountsUpdated([]))
        #expect(try await peer.event() == .accountsUpdated([]))
        await rig.f.finish()
    }
}
