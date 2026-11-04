import Foundation
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct TabForwardingTests {
    private func make(_ tunnel: EchoTunnel = EchoTunnel()) -> (PortForwards, TabForwarding, EchoTunnel) {
        let forwards = PortForwards(source: { tunnel })
        return (forwards, TabForwarding(forwards: forwards), tunnel)
    }

    @Test func targetForALoopbackURLLeasesAForwardAndReturnsTheForwardedURL() async throws {
        let (forwards, tab, _) = make()
        let target = try await tab.target(for: URL(string: "http://localhost:3000/a?b=1#c")!)
        let local = try #require(await forwards.activeRemotePorts == [3000] ? tab.rewrite.forwards[3000] : nil)
        #expect(target.absoluteString == "http://localhost:\(local)/a?b=1#c")
        #expect(tab.original(target).absoluteString == "http://localhost:3000/a?b=1#c")
        #expect(tab.original(target.absoluteString) == "http://localhost:3000/a?b=1#c")
        await tab.release()
    }

    @Test func aSecondURLOnTheSamePortReusesTheLease() async throws {
        let (forwards, tab, _) = make()
        let first = try await tab.target(for: URL(string: "http://localhost:3000/a")!)
        let second = try await tab.target(for: URL(string: "http://127.0.0.1:3000/b")!)
        #expect(first.port == second.port)
        #expect(await forwards.activeRemotePorts == [3000])
        await tab.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
    }

    /// Edge: URLs that are not the host's loopback pass through and lease nothing; an already-forwarded URL is returned as is.
    @Test func otherURLsPassThroughWithoutALease() async throws {
        let (forwards, tab, _) = make()
        let outside = URL(string: "https://example.com/x")!
        #expect(try await tab.target(for: outside) == outside)
        #expect(await forwards.activeRemotePorts.isEmpty)
        let target = try await tab.target(for: URL(string: "http://localhost:3000/")!)
        #expect(try await tab.target(for: target) == target)
        #expect(await forwards.activeRemotePorts == [3000])
        await tab.release()
    }

    /// Edge: simultaneous first targets for one port take one lease (no leaked reference: one release closes the listener).
    @Test func concurrentTargetsForOnePortTakeOneLease() async throws {
        let (forwards, tab, _) = make()
        let tasks = (0..<8).map { index in
            Task { @MainActor in try await tab.target(for: URL(string: "http://localhost:3000/\(index)")!) }
        }
        for task in tasks { _ = try await task.value }
        #expect(await forwards.activeRemotePorts == [3000])
        await tab.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
    }

    /// Two tabs share the host's listener; it stays until both release (a second window, or Open in Default Browser).
    @Test func twoTabsShareOneListenerUntilBothRelease() async throws {
        let (forwards, tabA, tunnel) = make()
        let tabB = TabForwarding(forwards: forwards)
        // The tunnel outlives every lease (no async `withExtendedLifetime`: the deferred sync one marks the end).
        defer { withExtendedLifetime(tunnel) {} }
        _ = try await tabA.target(for: URL(string: "http://localhost:3000/")!)
        _ = try await tabB.target(for: URL(string: "http://localhost:3000/")!)
        #expect(tabA.rewrite.forwards[3000] == tabB.rewrite.forwards[3000])
        await tabA.release()
        #expect(await forwards.activeRemotePorts == [3000])
        await tabB.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
    }

    /// Edge: `release()` while a first `target` is still suspended in `lease`: that call throws `.closed` and gives the
    /// lease it then gets back (no listener left behind).
    @Test func releaseDuringAnInFlightLeaseThrowsAndReturnsTheLease() async throws {
        let gate = OpenGate()
        defer { gate.open() }
        let forwards = PortForwards(source: { nil }, start: { port, binding, source in
            await gate.wait()
            return try await ForwardListener.start(remotePort: port, binding: binding, source: source)
        }, afterStart: {})
        let tab = TabForwarding(forwards: forwards)
        let call = Task { @MainActor in try await tab.target(for: URL(string: "http://localhost:3000/")!) }
        #expect(await pollUntil { await forwards.waitingOnStart == 1 })
        await tab.release()
        gate.open()
        await #expect(throws: PortForwardError.closed) { _ = try await call.value }
        #expect(await forwards.activeRemotePorts.isEmpty)
        #expect(tab.rewrite.forwards.isEmpty)
    }

    @Test func afterReleaseTargetsThrowAndTheMappingIsEmpty() async throws {
        let (_, tab, _) = make()
        _ = try await tab.target(for: URL(string: "http://localhost:3000/")!)
        await tab.release()
        #expect(tab.rewrite.forwards.isEmpty)
        await #expect(throws: PortForwardError.closed) { _ = try await tab.target(for: URL(string: "http://localhost:3000/")!) }
        await tab.release()
    }

    /// Edge: the registry closed under the tab (host removed): target throws instead of hanging.
    @Test func aClosedRegistryMakesTargetThrow() async throws {
        let (forwards, tab, _) = make()
        await forwards.closeAll()
        await #expect(throws: PortForwardError.closed) { _ = try await tab.target(for: URL(string: "http://localhost:3000/")!) }
    }

    @Test func isRefusedFollowsTheForwardsRefusal() async throws {
        let (_, tab, tunnel) = make()
        tunnel.refuse(3000)
        let target = try await tab.target(for: URL(string: "http://localhost:3000/")!)
        let socket = try await LocalSocket(port: UInt16(target.port!))
        #expect(await socket.receive() == nil)
        #expect(tab.isRefused(URL(string: "http://localhost:3000/x")!))
        #expect(!tab.isRefused(URL(string: "http://localhost:4000/")!))
        await tab.release()
    }

    /// Edge: the lease's local listener died: `isRefused` never blames the host, `isForwardStopped` says so, and the next
    /// `target` gives the dead lease back and leases a live port (rewrite updated).
    @Test func aStoppedLeaseIsReplacedByTheNextTarget() async throws {
        let started = Locked<[ForwardListener]>([])
        let tunnel = EchoTunnel()
        tunnel.refuse(3000)
        let forwards = PortForwards(source: { tunnel }, start: { port, binding, source in
            let listener = try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            started.withLock { $0.append(listener) }
            return listener
        }, afterStart: {})
        let tab = TabForwarding(forwards: forwards)
        let page = URL(string: "http://localhost:3000/a")!
        let first = try await tab.target(for: page)
        let refusedSocket = try await LocalSocket(port: UInt16(first.port!))
        #expect(await refusedSocket.receive() == nil)
        #expect(tab.isRefused(page))
        let dead = try #require(started.withLock { $0.first })
        dead.stop()
        await dead.closed()
        #expect(!tab.isRefused(page))
        #expect(tab.isForwardStopped(page))
        tunnel.accept(3000)
        let second = try await tab.target(for: page)
        #expect(started.withLock { $0.count } == 2)
        #expect(!tab.isForwardStopped(page))
        #expect(tab.rewrite.forwards[3000] == UInt16(second.port!))
        #expect(tab.original(second) == page)
        let socket = try await LocalSocket(port: UInt16(second.port!))
        #expect(await socket.send(Data("ok".utf8)))
        #expect(await socket.receive(exactly: 2) == Data("ok".utf8))
        socket.close()
        #expect(await forwards.activeRemotePorts == [3000])
        await tab.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
    }
}
