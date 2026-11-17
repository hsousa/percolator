import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DaemonShutdownTests {
    func handler(_ f: ManagerFixture, shutdown: ShutdownRequests?) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test, shutdown: shutdown)
    }

    @Test func withoutAHandlerTheRequestIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        guard case .failure(let error) = await handler(f, shutdown: nil).handle(.daemonShutdown(DaemonShutdownParams())) else {
            Issue.record("expected a refusal"); return
        }
        #expect(error.code == .invalidRequest)
        guard case .failure(let unset) = await handler(f, shutdown: ShutdownRequests()).handle(.daemonShutdown(DaemonShutdownParams())) else {
            Issue.record("expected a refusal with no handler set"); return
        }
        #expect(unset.code == .invalidRequest)
    }

    @Test(arguments: [nil, false, true] as [Bool?])
    func theRequestIsAnsweredAndAnnounced(restart: Bool?) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let asked = Mutex<[Bool]>([])
        let released = Mutex(0)
        let requests = ShutdownRequests()
        requests.set({ restart in asked.withLock { $0.append(restart) }; return true }, release: { released.withLock { $0 += 1 } })
        var events = f.hub.subscribe().makeAsyncIterator()
        #expect(await handler(f, shutdown: requests).handle(.daemonShutdown(DaemonShutdownParams(restart: restart))) == .accepted)
        #expect(asked.withLock { $0 } == [restart ?? false])
        #expect(released.withLock { $0 } == 1)
        #expect(await events.next()?.event == .daemonStopping(DaemonStopping(restart: restart ?? false)))
    }

    @Test func aRequestWhileAShutdownRunsIsAnsweredAndAnnouncesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let requests = ShutdownRequests()
        let released = Mutex(0)
        requests.set({ _ in false }, release: { released.withLock { $0 += 1 } })  // the coordinator already began
        var events = f.hub.subscribe().makeAsyncIterator()
        #expect(await handler(f, shutdown: requests).handle(.daemonShutdown(DaemonShutdownParams(restart: true))) == .accepted)
        // The next event is the sidebar's, not a stopping notice.
        _ = try await f.manager.applySidebar(SidebarApplyParams(ops: [.setProjectSort(.alphabetical)]))
        guard case .sidebar? = await events.next()?.event else { Issue.record("a stopping notice was published"); return }
        #expect(released.withLock { $0 } == 0)  // nothing was claimed, so nothing is released
    }

    /// Reads events until the `daemon.stopping` notice (other host events may come first).
    private func nextStopping(_ events: inout AsyncStream<SequencedEvent>.Iterator) async -> DaemonStopping? {
        while let event = await events.next() {
            if case .daemonStopping(let stopping) = event.event { return stopping }
        }
        return nil
    }

    /// End to end over the socket: the answer and the notice both reach the client, and a second request is a no-op.
    @Test(.timeLimit(.minutes(1))) func aLocalClientGetsTheAnswerAndTheNotice() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        let asked = Mutex<[Bool]>([])
        daemon.onShutdownRequest({ restart in
            asked.withLock { $0.append(restart); return $0.count == 1 }
        }, release: {})
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        var events = client.events.makeAsyncIterator()
        #expect(try await client.request(.daemonShutdown(DaemonShutdownParams(restart: false))) == .accepted)
        #expect(await nextStopping(&events) == DaemonStopping(restart: false))
        #expect(try await client.request(.daemonShutdown(DaemonShutdownParams(restart: true))) == .accepted)
        #expect(asked.withLock { $0 } == [false, true])
        // Events are ordered: a sidebar change after the second request is published after any notice it would have made.
        _ = try await client.request(.sidebarApply(SidebarApplyParams(ops: [.setProjectSort(.alphabetical)])))
        while let event = await events.next() {
            if case .daemonStopping = event.event { Issue.record("a second daemon.stopping arrived"); break }
            if case .sidebar = event.event { break }
        }
        await client.close()
        await daemon.stop()
    }

    /// With the real coordinator: the client has the answer and the notice before the injected exit runs, with the
    /// requested code.
    @Test(.timeLimit(.minutes(1)), arguments: [(false, Int32(0)), (true, Int32(75))])
    func theExitComesAfterTheAnswerAndTheNotice(restart: Bool, code: Int32) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        let log = Mutex<[String]>([])
        let clock = ManualClock()
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .milliseconds(200), clock: clock, stop: {
            log.withLock { $0.append("stop") }
        }, exit: { code in log.withLock { $0.append("exit \(code)") } })
        daemon.onShutdownRequest({ coordinator.requested(restart: $0) }, release: { coordinator.releaseRequested() })
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        var events = client.events.makeAsyncIterator()
        #expect(try await client.request(.daemonShutdown(DaemonShutdownParams(restart: restart))) == .accepted)
        log.withLock { $0.append("answer") }
        #expect(await nextStopping(&events) == DaemonStopping(restart: restart))
        log.withLock { $0.append("notice") }
        await clock.waitForSleepers()  // the grace holds the stop until it elapses
        #expect(log.withLock { $0 } == ["answer", "notice"])
        clock.advance(by: .milliseconds(200))
        _ = await waitFor { log.withLock { $0.count } >= 4 }
        #expect(log.withLock { $0 } == ["answer", "notice", "stop", "exit \(code)"])
        await client.close()
        await daemon.stop()
    }
}
