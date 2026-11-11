import CryptoKit
import Foundation
import Synchronization
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

/// A client-side transport that reports each `notSubscribed` refusal the daemon answers on it (`onRefusal`), so a
/// test can tell "joined first" from "refused, re-joined, retried".
final class RefusalCountingTransport: FrameTransport, Sendable {
    private let base: any FrameTransport
    let frames: AsyncThrowingStream<Frame, any Error>
    private let pump: Task<Void, Never>

    init(_ base: any FrameTransport, onRefusal: @escaping @Sendable () -> Void) {
        self.base = base
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self)
        frames = stream
        pump = Task {
            do {
                for try await frame in base.frames {
                    if frame.kind == .control, case .response(_, .failure(let error))? = try? Envelope(frame: frame),
                       error.code == .notSubscribed {
                        onRefusal()
                    }
                    continuation.yield(frame)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    func start() async throws { try await base.start() }
    func send(_ frame: Frame) async throws { try await base.send(frame) }
    func cancel() {
        base.cancel()
        pump.cancel()
    }
}

/// Dials the fixture's server as a paired remote device (Noise over a loopback pair), one new connection per `connect`;
/// `dropCurrent()` cuts the latest one (a lost network). `refusals` counts `notSubscribed` answers on every connection.
final class RemoteFixtureConnector: DaemonConnecting, Sendable {
    private let server: DaemonServer
    private let key: Curve25519.KeyAgreement.PrivateKey
    private let current = Mutex<SecureTransport?>(nil)
    private let count = Mutex(0)
    private let refusalCount = Mutex(0)

    init(server: DaemonServer, key: Curve25519.KeyAgreement.PrivateKey) {
        self.server = server
        self.key = key
    }

    var connects: Int { count.withLock { $0 } }
    var refusals: Int { refusalCount.withLock { $0 } }

    func connect() async throws -> any DaemonLink {
        let (client, served) = LoopbackTransport.pair()
        server.adopt(served, kind: .remote(source: "10.0.0.1"))
        let secure = SecureTransport(base: client, role: .initiator, staticKey: key)
        try await secure.start()
        current.withLock { $0 = secure }
        count.withLock { $0 += 1 }
        let counted = RefusalCountingTransport(secure) { [self] in refusalCount.withLock { $0 += 1 } }
        let (daemon, welcome) = try await DaemonClient.connect(transport: counted, clientKind: .test)
        return DaemonClientLink(client: daemon, welcome: welcome)
    }

    func dropCurrent() { current.withLock { $0 }?.cancel() }
}

/// End to end (#226): a remote `DaemonStore`'s per-session models join their session's topic on their own, so the
/// daemon admits their streams without anyone sending `sub` by hand, and again after a reconnect.
@MainActor @Suite(.timeLimit(.minutes(1))) struct RemoteTopicJoinTests {
    static let host = HostID(rawValue: "t")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/tmp/demo", isGitRepository: true)
    static let sessionA = SessionID(host: host, local: "a")
    static let agentA = AgentID(host: host, local: "agent-a")
    static let terminalA = TerminalID(host: host, local: "term-a")
    static let ghost = AgentID(host: host, local: "ghost")

    @MainActor struct Rig {
        let f: RemoteFixture
        let conversations: ScriptedConversations
        let diffs: HeldDiffs
        let files: HeldFiles
        let terminals: FakeTerminals
        let connector: RemoteFixtureConnector
        let store: DaemonStore

        static func make() async throws -> Rig {
            let conversations = ScriptedConversations()
            let diffs = HeldDiffs()
            let files = HeldFiles()
            let terminals = FakeTerminals(known: [terminalA])
            let sessions = FakeSessions(agents: [agentA: sessionA], terminals: [terminalA: sessionA])
            let f = try await RemoteFixture(conversations: conversations, terminals: terminals, diffs: diffs, files: files, sessions: sessions)
            // The client resolves an agent's or terminal's session from its mirror, so the Welcome must list it.
            let demo = project
            _ = try await f.store.addProject(at: demo.path) { demo }
            let terminal = TerminalInfo(id: terminalA, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
            try await f.store.insert(Session(
                id: sessionA, projectID: project.id, name: "main", workspace: .root, status: .idle,
                agents: [Agent(id: agentA, conversationID: nil, previousConversationIDs: [])], terminals: [terminal],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
            ))
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            let connector = RemoteFixtureConnector(server: f.server, key: key)
            let store = DaemonStore(connector: connector, sleep: { _ in try await Task.sleep(for: .milliseconds(10)) })
            return Rig(f: f, conversations: conversations, diffs: diffs, files: files, terminals: terminals, connector: connector, store: store)
        }

        func finish() async {
            await store.stop()
            await f.finish()
        }
    }

    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        for _ in 0 ..< 500 {
            if await condition() { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        return false
    }

    private func isConnected(_ store: DaemonStore) -> Bool { if case .connected = store.connection { true } else { false } }

    @Test func everyPerSessionStreamGoesLiveWithoutAManualSub() async throws {
        let rig = try await Rig.make()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await rig.conversations.enqueue(.stream(ConversationSnapshot(agentID: Self.agentA, conversation: Conversation(), seq: 0), events))
        rig.store.start()
        #expect(await eventually { isConnected(rig.store) })

        let diffs = DiffSessionRegistry(store: rig.store)
        let files = FilesSessionRegistry(store: rig.store)
        let agents = AgentSessionRegistry(store: rig.store)
        let terminals = TerminalSessionRegistry(store: rig.store)
        let diff = diffs.acquire(Self.sessionA)
        let tree = files.acquire(Self.sessionA)
        let agent = agents.acquire(Self.agentA)
        let terminal = terminals.acquire(Self.terminalA)

        #expect(await eventually { diff.phase == .live })
        #expect(await eventually { tree.phase == .live })
        #expect(await eventually { agent.phase == .live })
        #expect(await eventually { terminal.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)
        #expect(await rig.diffs.calls == 1)
        #expect(await rig.files.calls == 1)
        #expect(await rig.conversations.calls == 1)
        #expect(await rig.terminals.attached == 1)

        feed.finish()
        await diff.stop()
        await tree.stop()
        await agent.stop()
        await terminal.stop()
        await rig.finish()
    }

    /// Each kind on its own, so no other model's hold lets it in.
    @Test func aDiffAloneJoinsItsTopic() async throws {
        let rig = try await Rig.make()
        rig.store.start()
        let diff = DiffSessionRegistry(store: rig.store).acquire(Self.sessionA)
        #expect(await eventually { diff.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)
        await diff.stop()
        await rig.finish()
    }

    @Test func filesAloneJoinItsTopic() async throws {
        let rig = try await Rig.make()
        rig.store.start()
        let tree = FilesSessionRegistry(store: rig.store).acquire(Self.sessionA)
        #expect(await eventually { tree.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)
        await tree.stop()
        await rig.finish()
    }

    @Test func anAgentAloneJoinsItsSessionsTopic() async throws {
        let rig = try await Rig.make()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await rig.conversations.enqueue(.stream(ConversationSnapshot(agentID: Self.agentA, conversation: Conversation(), seq: 0), events))
        rig.store.start()
        let agent = AgentSessionRegistry(store: rig.store).acquire(Self.agentA)
        #expect(await eventually { agent.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)
        feed.finish()
        await agent.stop()
        await rig.finish()
    }

    @Test func aTerminalAloneJoinsItsSessionsTopic() async throws {
        let rig = try await Rig.make()
        rig.store.start()
        let terminal = TerminalSessionRegistry(store: rig.store).acquire(Self.terminalA)
        #expect(await eventually { terminal.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)
        await terminal.stop()
        await rig.finish()
    }

    /// The counting seam itself: a diff with no topic is refused (and keeps retrying).
    @Test func aDiffWithoutItsTopicIsRefused() async throws {
        let rig = try await Rig.make()
        rig.store.start()
        let store = rig.store
        let diff = DiffSession(session: Self.sessionA, source: { store.client }, sleep: { _ in try await Task.sleep(for: .milliseconds(10)) })
        diff.start()
        #expect(await eventually { rig.connector.refusals >= 2 })
        #expect(diff.phase == .reconnecting)
        await diff.stop()
        await rig.finish()
    }

    @Test func diffAndFilesGoLiveAgainAfterTheConnectionDrops() async throws {
        let rig = try await Rig.make()
        rig.store.start()
        #expect(await eventually { isConnected(rig.store) })
        let diffs = DiffSessionRegistry(store: rig.store)
        let files = FilesSessionRegistry(store: rig.store)
        let diff = diffs.acquire(Self.sessionA)
        let tree = files.acquire(Self.sessionA)
        #expect(await eventually { diff.phase == .live && tree.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)

        // The new connection starts with no topics: the store joins again before the models resubscribe.
        rig.connector.dropCurrent()
        #expect(await eventually { rig.connector.connects == 2 })
        #expect(await eventually { await rig.diffs.calls == 2 && diff.phase == .live })
        #expect(await eventually { await rig.files.calls == 2 && tree.phase == .live })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)

        await diff.stop()
        await tree.stop()
        await rig.finish()
    }

    @Test func anAgentWhoseSessionNobodyKnowsIsUnavailableNotRetriedForever() async throws {
        let rig = try await Rig.make()
        rig.store.start()
        #expect(await eventually { isConnected(rig.store) })
        let agents = AgentSessionRegistry(store: rig.store)
        let agent = agents.acquire(Self.ghost)
        // Nothing to join (the mirror can't place it); the daemon can't either and answers the stream's own `notFound`.
        #expect(await eventually { agent.phase == .unavailable })
        // Joined before subscribing: the daemon never had to refuse (a refuse, re-join, retry would also end live).
        #expect(rig.connector.refusals == 0)
        #expect(await rig.conversations.calls == 1)
        await agent.stop()
        await rig.finish()
    }
}
