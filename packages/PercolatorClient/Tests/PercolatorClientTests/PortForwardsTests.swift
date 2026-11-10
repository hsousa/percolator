import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// Holds the tunnel `PortForwards` asks for, so a test can swap it (a reconnect) or empty it (not connected).
final class TunnelBox: Sendable {
    private let tunnel = Mutex<(any PortTunnelOpening)?>(nil)
    init(_ tunnel: (any PortTunnelOpening)?) { self.tunnel.withLock { $0 = tunnel } }
    func set(_ new: (any PortTunnelOpening)?) { tunnel.withLock { $0 = new } }
    var current: (any PortTunnelOpening)? { tunnel.withLock { $0 } }
}

@Suite(.timeLimit(.minutes(1))) struct PortForwardsTests {
    private func forwards(_ box: TunnelBox) -> PortForwards { PortForwards(source: { box.current }) }

    @Test func aLeaseListensOnLoopbackAndEchoesThroughTheTunnel() async throws {
        let box = TunnelBox(EchoTunnel())
        let f = forwards(box)
        let lease = try await f.lease(remotePort: 5173)
        #expect(lease.remotePort == 5173)
        #expect(lease.localPort != 0)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data("ping".utf8)))
        #expect(await socket.receive(exactly: 4) == Data("ping".utf8))
        socket.close()
        await lease.release()
    }

    /// A payload several windows long goes through both pumps with the credit window working both ways.
    @Test func aMultiMegabytePayloadRoundTrips() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let lease = try await f.lease(remotePort: 1)
        let socket = try await LocalSocket(port: lease.localPort)
        let payload = Data((0..<(3 * PortWire.window)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let writer = Task { await socket.send(payload) }
        let echoed = await socket.receive(exactly: payload.count)
        #expect(await writer.value)
        #expect(echoed == payload)
        socket.close()
        await lease.release()
    }

    @Test func leasesAreRefCountedAndTheLastReleaseClosesTheListener() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let a = try await f.lease(remotePort: 3000)
        let b = try await f.lease(remotePort: 3000)
        #expect(a.localPort == b.localPort)
        await a.release()
        // One lease left: the listener still accepts.
        let still = try await LocalSocket(port: b.localPort)
        still.close()
        await b.release()
        // The last release returns once the port is closed. Asserted on the listener, never by connecting: the parallel
        // run's other forwards share the Debug fallback range and re-bind a freed port at once (#377).
        #expect(b.isStopped && b.isClosed)
        #expect(await f.activeRemotePorts.isEmpty)
    }

    /// Edge: release is idempotent: a double release must not steal another lease's reference.
    @Test func releasingTwiceDoesNotDropAnotherLease() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let a = try await f.lease(remotePort: 3001)
        let b = try await f.lease(remotePort: 3001)
        await a.release()
        await a.release()
        let socket = try await LocalSocket(port: b.localPort)
        socket.close()
        await b.release()
    }

    /// Edge: ten simultaneous first leases share one listener.
    @Test func concurrentFirstLeasesShareOneListener() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let leases = try await withThrowingTaskGroup(of: PortForwardLease.self) { group in
            for _ in 0..<10 { group.addTask { try await f.lease(remotePort: 3002) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(leases.map(\.localPort)).count == 1)
        #expect(await f.activeRemotePorts == [3002])
        for lease in leases { await lease.release() }
        #expect(await f.activeRemotePorts.isEmpty)
    }

    @Test func differentRemotePortsGetDifferentListeners() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let a = try await f.lease(remotePort: 4001)
        let b = try await f.lease(remotePort: 4002)
        #expect(a.localPort != b.localPort)
        await a.release()
        await b.release()
    }

    @Test func portZeroIsRejected() async {
        let f = forwards(TunnelBox(EchoTunnel()))
        await #expect(throws: PortForwardError.invalidPort) { _ = try await f.lease(remotePort: 0) }
    }

    /// Edge: not connected (no tunnel): the accepted socket is closed at once and the listener stays.
    @Test func withNoTunnelAnAcceptedSocketIsClosedAndTheListenerStays() async throws {
        let box = TunnelBox(nil)
        let f = forwards(box)
        let lease = try await f.lease(remotePort: 6000)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.receive() == nil)
        // Connected again: the same port works.
        box.set(EchoTunnel())
        let again = try await LocalSocket(port: lease.localPort)
        #expect(await again.send(Data("x".utf8)))
        #expect(await again.receive(exactly: 1) == Data("x".utf8))
        again.close()
        await lease.release()
    }

    /// Edge: a refused remote port closes the socket and marks the lease; a later success clears the mark.
    @Test func aRefusedPortClosesTheSocketAndMarksTheLease() async throws {
        let tunnel = EchoTunnel()
        tunnel.refuse(7000)
        let f = forwards(TunnelBox(tunnel))
        let lease = try await f.lease(remotePort: 7000)
        #expect(!lease.isRefused)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.receive() == nil)
        #expect(lease.isRefused)
        tunnel.accept(7000)
        let ok = try await LocalSocket(port: lease.localPort)
        #expect(await ok.send(Data("y".utf8)))
        #expect(await ok.receive(exactly: 1) == Data("y".utf8))
        #expect(!lease.isRefused)
        ok.close()
        await lease.release()
    }

    /// A dropped host connection ends open streams (the local socket closes) but keeps the listener, same port; after the
    /// reconnect (a new tunnel) a new connection works: this is why a reload works.
    @Test func aDroppedHostConnectionClosesSocketsButKeepsTheListener() async throws {
        let first = EchoTunnel()
        let box = TunnelBox(first)
        let f = forwards(box)
        let lease = try await f.lease(remotePort: 8000)
        let open = try await LocalSocket(port: lease.localPort)
        #expect(await open.send(Data("a".utf8)))
        #expect(await open.receive(exactly: 1) == Data("a".utf8))
        first.dropAll()
        #expect(await open.receive() == nil)
        let port = lease.localPort
        box.set(EchoTunnel())
        let after = try await LocalSocket(port: port)
        #expect(await after.send(Data("b".utf8)))
        #expect(await after.receive(exactly: 1) == Data("b".utf8))
        after.close()
        await lease.release()
    }

    /// Edge: closeAll (host removed, app quit) closes every listener and its sockets; a later lease is refused.
    @Test func closeAllClosesListenersAndSocketsAndRefusesNewLeases() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let lease = try await f.lease(remotePort: 9000)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data("z".utf8)))
        _ = await socket.receive(exactly: 1)
        await f.closeAll()
        #expect(await socket.receive() == nil)
        // Closed listener asserted on its state, not by connecting to a port another forward may have re-bound (#377).
        #expect(lease.isStopped && lease.isClosed)
        await #expect(throws: PortForwardError.closed) { _ = try await f.lease(remotePort: 9000) }
    }

    /// Edge: releasing the last lease closes accepted sockets too (a tab closed mid-download).
    @Test func lastReleaseClosesAcceptedSockets() async throws {
        let f = forwards(TunnelBox(EchoTunnel()))
        let lease = try await f.lease(remotePort: 9001)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data("q".utf8)))
        _ = await socket.receive(exactly: 1)
        await lease.release()
        #expect(await socket.receive() == nil)
    }

    /// Edge (lease bookkeeping): leases A and B wait on one start; A resumes, takes it and releases it (stopped) while B is
    /// held back; C starts a new listener; B must join C's start, never take the stopped listener, nor clear C's start.
    @Test func aWaiterOnAReleasedStartJoinsTheNextStartInsteadOfTakingTheStoppedListener() async throws {
        let startGates = [OpenGate(), OpenGate()]
        let starts = Locked(0)
        let resumed = Locked(0)
        let holdSecond = OpenGate()
        let box = TunnelBox(EchoTunnel())
        let f = PortForwards(source: { box.current }, start: { port, binding, source in
            let index = starts.withLock { count -> Int in
                count += 1
                return count
            }
            if index <= startGates.count { await startGates[index - 1].wait() }
            return try await ForwardListener.start(remotePort: port, binding: binding, source: source)
        }, afterStart: {
            let index = resumed.withLock { count -> Int in
                count += 1
                return count
            }
            if index == 2 { await holdSecond.wait() }
        })
        defer {
            for gate in startGates { gate.open() }
            holdSecond.open()
        }
        let done = Locked<[Int: PortForwardLease]>([:])
        let first = Task { let lease = try await f.lease(remotePort: 3100); done.withLock { $0[0] = lease } }
        let second = Task { let lease = try await f.lease(remotePort: 3100); done.withLock { $0[1] = lease } }
        #expect(await pollUntil { await f.waitingOnStart == 2 })
        startGates[0].open()
        // One of the two takes the listener; the other is held after its wait (resumed second).
        #expect(await pollUntil { done.withLock { $0.count } == 1 && resumed.withLock { $0 } == 2 })
        let (takerIndex, taker) = try #require(done.withLock { $0.first })
        let heldTask = takerIndex == 0 ? second : first
        await taker.release()
        let third = Task { try await f.lease(remotePort: 3100) }
        #expect(await pollUntil { starts.withLock { $0 } == 2 })
        holdSecond.open()
        // The held lease now waits on the second start alongside the third.
        #expect(await pollUntil { await f.waitingOnStart == 2 })
        startGates[1].open()
        try await heldTask.value
        let thirdLease = try await third.value
        let heldLease = try #require(done.withLock { $0[1 - takerIndex] })
        #expect(heldLease.localPort == thirdLease.localPort)
        #expect(await f.activeRemotePorts == [3100])
        let socket = try await LocalSocket(port: heldLease.localPort)
        #expect(await socket.send(Data("live".utf8)))
        #expect(await socket.receive(exactly: 4) == Data("live".utf8))
        socket.close()
        await heldLease.release()
        await thirdLease.release()
        #expect(await f.activeRemotePorts.isEmpty)
        await #expect(throws: (any Error).self) { _ = try await LocalSocket(port: thirdLease.localPort) }
    }

    /// Edge: `closeAll` while a first lease's listener is still starting returns only once that listener is closed too.
    @Test func closeAllWaitsForAListenerStillStarting() async throws {
        let gate = OpenGate()
        let bound = Locked<UInt16>(0)
        let f = PortForwards(source: { nil }, start: { port, binding, source in
            await gate.wait()
            let listener = try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            bound.withLock { $0 = listener.localPort }
            return listener
        }, afterStart: {})
        defer { gate.open() }
        let lease = Task { try await f.lease(remotePort: 3200) }
        #expect(await pollUntil { await f.waitingOnStart == 1 })
        let returned = Locked(false)
        let closer = Task {
            await f.closeAll()
            returned.withLock { $0 = true }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!returned.withLock { $0 })
        gate.open()
        await closer.value
        let port = bound.withLock { $0 }
        #expect(port != 0)
        await #expect(throws: (any Error).self) { _ = try await LocalSocket(port: port) }
        await #expect(throws: PortForwardError.closed) { _ = try await lease.value }
    }

    /// Edge: a listener that died after ready (`.failed` -> `stop()`) is never handed out again: the next lease starts a
    /// fresh one on a new, live port; the dead lease's release is a no-op for the new forward.
    @Test func aStoppedListenerIsReplacedByTheNextLease() async throws {
        let started = Locked<[ForwardListener]>([])
        let f = PortForwards(source: { EchoTunnel() }, start: { port, binding, source in
            let listener = try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            started.withLock { $0.append(listener) }
            return listener
        }, afterStart: {})
        let dead = try await f.lease(remotePort: 3300)
        #expect(!dead.isStopped)
        let first = try #require(started.withLock { $0.first })
        first.stop()
        await first.closed()
        #expect(dead.isStopped)
        let fresh = try await f.lease(remotePort: 3300)
        #expect(!fresh.isStopped)
        #expect(started.withLock { $0.count } == 2)
        let socket = try await LocalSocket(port: fresh.localPort)
        #expect(await socket.send(Data("live".utf8)))
        #expect(await socket.receive(exactly: 4) == Data("live".utf8))
        socket.close()
        await dead.release()
        #expect(await f.activeRemotePorts == [3300])
        await fresh.release()
        #expect(await f.activeRemotePorts.isEmpty)
    }
}
