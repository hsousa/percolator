import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// "Restart when idle" over the wire (#494, ADR 0006): `daemon.shutdown{whenIdle}`, `daemon.cancelDrain`, and the drain a
/// mismatched hello asks for.
@Suite(.timeLimit(.minutes(1))) struct DaemonDrainRequestTests {
    private static let heldTurn = ["#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one"), "#await"]

    private struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let asked: Locked<[Bool]>
        let session: Session
        var agent: AgentID { session.agents[0].id }

        func hello(_ transport: String?, kind: ClientKind = .mac, flag: Bool? = true) async -> ProtocolError? {
            let hello = Hello(protocolVersion: 999, clientKind: kind, transport: transport, restartWhenIdle: flag)
            guard case let .failure(error) = await handler.handle(.hello(hello)) else { return nil }
            return error
        }
    }

    /// A handler whose stop requests are recorded; the agent mid-turn when `busy`.
    private func rig(busy: Bool = true) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true)
        let asked = Locked<[Bool]>([])
        let requests = ShutdownRequests()
        requests.set({ restart in asked.withLock { $0.append(restart) }; return true }, release: {})
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            shutdown: requests, drainClock: ManualClock()
        )
        let session = try await f.rootSession()
        if busy {
            try f.fake.enqueue(Self.heldTurn)
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "one"))
            #expect(await TerminalProbe.eventually { await f.agents.isInTurn(session.agents[0].id) })
        }
        return Rig(f: f, handler: handler, asked: asked, session: session)
    }

    @Test func aLocalMismatchedHelloWithTheFlagStartsADrainAndSeesIt() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let error = await r.hello(ConnectionKind.localTransportName)
        #expect(error?.code == .versionMismatch)
        let drain = try #require(error?.mismatch?.drain)
        #expect(drain.action == .restart)
        #expect(drain.blockers.map(\.kind) == [.turn])
        #expect(await r.f.store.drain == drain)
        #expect(await r.f.manager.draining)
        #expect(r.asked.withLock { $0 }.isEmpty)
        // A later hello without the flag still sees the drain under way.
        #expect(await r.hello(ConnectionKind.localTransportName, flag: nil)?.mismatch?.drain == drain)
        // One with it leaves a drain under way as it is (a quit stays a quit).
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: false, whenIdle: true))) == .accepted)
        #expect(await r.hello(ConnectionKind.localTransportName)?.mismatch?.drain?.action == .quit)
        await r.handler.drainer.cancel()
        await r.f.agents.stop([r.agent])
    }

    @Test(arguments: [("remote", ClientKind.ios), (nil, ClientKind.mac), ("local", ClientKind.tool)] as [(String?, ClientKind)])
    func onlyALocalNonToolHelloCanAskAndOnlyItSeesTheDrain(transport: String?, kind: ClientKind) async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let error = await r.hello(transport, kind: kind)
        #expect(error?.mismatch?.drain == nil)
        #expect(await r.f.store.drain == nil)
        #expect(await !r.f.manager.draining)
        await r.f.agents.stop([r.agent])
    }

    @Test func aFlagWithoutAMismatchIsIgnored() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .mac, transport: "local", restartWhenIdle: true)
        guard case let .welcome(welcome) = await r.handler.handle(.hello(hello)) else { Issue.record("expected welcome"); return }
        #expect(welcome.snapshot.drain == nil)
        #expect(await !r.f.manager.draining)
        await r.f.agents.stop([r.agent])
    }

    @Test func shutdownWhenIdleDrainsThenCancelDrainGivesItUp() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: false, whenIdle: true))) == .accepted)
        #expect(await r.f.store.drain?.action == .quit)
        #expect(r.asked.withLock { $0 }.isEmpty)
        #expect(await r.handler.handle(.daemonCancelDrain) == .accepted)
        #expect(await r.f.store.drain == nil)
        #expect(await !r.f.manager.draining)
        // Nothing to cancel: still accepted.
        #expect(await r.handler.handle(.daemonCancelDrain) == .accepted)
        await r.f.agents.stop([r.agent])
    }

    @Test func shutdownWhenIdleWithoutHoldingLetsWorkRunAndAHelloDrainHolds() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let params = DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: false)
        #expect(await r.handler.handle(.daemonShutdown(params)) == .accepted)
        #expect(await r.f.store.drain?.holdsNewWork == false)
        #expect(await !r.f.manager.draining)
        // A request without the flag (an older client) holds again.
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true))) == .accepted)
        #expect(await r.f.store.drain?.holdsNewWork == true)
        #expect(await r.f.manager.draining)
        await r.handler.drainer.cancel()
        // A mismatched hello's drain always holds: that client can't work with this daemon anyway.
        #expect(await r.hello(ConnectionKind.localTransportName)?.mismatch?.drain?.holdsNewWork == true)
        #expect(await r.f.manager.draining)
        await r.handler.drainer.cancel()
        await r.f.agents.stop([r.agent])
    }

    @Test func aStopNowEndsADrainUnderWay() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true))) == .accepted)
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: true))) == .accepted)
        #expect(r.asked.withLock { $0 } == [true])
        #expect(await r.handler.drainer.isDraining == false)
        await r.f.agents.stop([r.agent])
    }

    @Test func anIdleDaemonAskedToStopWhenIdleStopsAtOnce() async throws {
        let r = try await rig(busy: false)
        defer { r.f.temp.remove() }
        var events = r.f.hub.subscribe().makeAsyncIterator()
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true))) == .accepted)
        #expect(r.asked.withLock { $0 } == [true])
        var sawDrain = false, sawStopping = false
        while !sawStopping, let event = await events.next() {
            if case .daemonDrain(let drain) = event.event { sawDrain = drain.drain?.isIdle == true }
            if case .daemonStopping = event.event { sawStopping = true }
        }
        #expect(sawDrain)
    }

    /// #1726: a running clone holds a restart up; a failed one that waits to be dismissed doesn't.
    @Test func aRunningCloneBlocksTheDrain() async throws {
        let r = try await rig(busy: false)
        defer { r.f.temp.remove() }
        let clone = ProjectClone(id: "c", url: "u", path: "/p")
        await r.f.store.setProjectClones([clone, ProjectClone(id: "d", url: "u", path: "/q", phase: .failed)])
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true))) == .accepted)
        #expect(await r.f.store.drain?.clones == 1)
        #expect(r.asked.withLock { $0 }.isEmpty)
        await r.f.store.setProjectClones([])
        #expect(await r.handler.handle(.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true))) == .accepted)
        #expect(r.asked.withLock { $0 } == [true])
    }

    @Test func withoutAHandlerAWhenIdleRequestIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case .failure(let error) = await handler.handle(.daemonShutdown(DaemonShutdownParams(whenIdle: true))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(error.code == .invalidRequest)
        // A mismatched hello's flag does nothing either.
        let hello = Hello(protocolVersion: 999, clientKind: .mac, transport: "local", restartWhenIdle: true)
        guard case let .failure(mismatch) = await handler.handle(.hello(hello)) else { Issue.record("expected failure"); return }
        #expect(mismatch.mismatch?.drain == nil)
    }
}
