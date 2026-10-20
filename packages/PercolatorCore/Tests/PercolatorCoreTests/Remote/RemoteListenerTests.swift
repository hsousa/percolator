import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PercolatorProtocol
@testable import PercolatorCore

/// What a `FakeListener` does on `start()`.
private enum StartMode: Sendable {
    /// Binds for real.
    case real
    /// Throws without binding (an address that can't be bound, deterministically).
    case unbindable
    /// Binds for real, then holds `start()` on the gate until the gate opens or the listener is stopped.
    case gated(Gate)
}

private struct Unbindable: Error {}

/// A real `WebSocketListener` behind `RemoteListening`, whose `start()` can fail or be held.
private final class FakeListener: RemoteListening {
    let inner: WebSocketListener
    let mode: StartMode
    private let bound = Mutex<UInt16?>(nil)

    init(host: String, port: UInt16, mode: StartMode) {
        inner = WebSocketListener(host: host, port: port)
        self.mode = mode
    }

    /// The port `inner` bound (set before a gated `start()` waits).
    var boundPort: UInt16? { bound.withLock { $0 } }
    var accepted: AsyncStream<WebSocketTransport> { inner.accepted }
    var stopped: AsyncStream<Void> { inner.stopped }

    func start() async throws -> UInt16 {
        if case .unbindable = mode { throw Unbindable() }
        let port = try await inner.start()
        bound.withLock { $0 = port }
        if case .gated(let gate) = mode { await gate.wait() }
        return port
    }

    func stop() {
        inner.stop()
        // As a real listener's `start()` ends once it is stopped.
        if case .gated(let gate) = mode { gate.open() }
    }
}

/// Every listener `RemoteListener` made, in order (the injected `makeListener`). `mode` picks each one's behaviour
/// from its address and how many that address had before.
private final class MadeListeners: Sendable {
    private let made = Mutex<[(address: String, listener: FakeListener)]>([])
    private let mode: @Sendable (String, Int) -> StartMode

    init(mode: @escaping @Sendable (String, Int) -> StartMode = { _, _ in .real }) {
        self.mode = mode
    }

    var all: [FakeListener] { made.withLock { $0.map(\.listener) } }
    var count: Int { made.withLock { $0.count } }
    func all(for address: String) -> [FakeListener] { made.withLock { $0.filter { $0.address == address }.map(\.listener) } }
    func count(for address: String) -> Int { all(for: address).count }

    func make(_ host: String, _ port: UInt16) -> any RemoteListening {
        made.withLock { made in
            let listener = FakeListener(host: host, port: port, mode: mode(host, made.filter { $0.address == host }.count))
            made.append((host, listener))
            return listener
        }
    }
}

/// A remote client over a real loopback WebSocket with a Noise handshake.
private func dialRemote(port: UInt16, key: Curve25519.KeyAgreement.PrivateKey = .init()) async throws -> (Peer, SecureTransport) {
    let ws = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
    let secure = SecureTransport(base: ws, role: .initiator, staticKey: key)
    try await secure.start()
    return (Peer(secure), secure)
}

/// Whether a plain listener can bind `port` on loopback now (the port is free).
private func portIsFree(_ port: UInt16) async -> Bool {
    let probe = WebSocketListener(host: "127.0.0.1", port: port)
    defer { probe.stop() }
    return (try? await probe.start()) != nil
}

@Suite(.timeLimit(.minutes(1))) struct RemoteListenerTests {
    private func listener(
        _ f: RemoteFixture, bind: [String] = ["127.0.0.1"], port: UInt16 = 0, made: MadeListeners = MadeListeners(),
        backoff: [Duration] = [.milliseconds(20)]
    ) -> RemoteListener {
        RemoteListener(
            config: ResolvedRemote(enabled: true, bind: bind, port: port), server: f.server, service: f.remote,
            makeListener: { made.make($0, $1) }, retryBackoff: backoff
        )
    }

    @Test func bindsPortZeroAndReportsTheBoundAddress() async throws {
        let f = try await RemoteFixture()
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        #expect(port != 0)
        let status = await listener.status
        #expect(status == RemoteStatus(enabled: true, listening: ["127.0.0.1:\(port)"], failure: nil, connections: 0, invitationOnly: false))
        // `remote.status` answers the same.
        #expect(await f.remote.handle(.remoteStatus) == .remoteStatus(status))
        await listener.stop()
        await f.finish()
    }

    @Test func invitationCreateAfterStopIsUnavailable() async throws {
        let f = try await RemoteFixture(listening: nil)
        let listener = listener(f)
        await listener.start()
        #expect(await f.remote.handle(.invitationCreate) != nil)
        await listener.stop()
        guard case .failure(let error)? = await f.remote.handle(.invitationCreate) else { Issue.record("expected a failure"); return }
        #expect(error.code == .remoteUnavailable)
        #expect(await f.remote.invitations?.open == nil)
        await f.finish()
    }

    @Test func pairedDeviceIsServedThroughTheListenerAsRemote() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, secure) = try await dialRemote(port: port, key: key)
        #expect(secure.peerStaticKey?.rawRepresentation == f.hostKey.publicKey.rawRepresentation)
        try await peer.hello()
        #expect(await f.handler.hellos.last?.transport == "remote")
        #expect(await listener.status.connections == 1)
        await listener.stop()
        await f.finish()
    }

    @Test func duplicateAddressesBindOnce() async throws {
        let f = try await RemoteFixture()
        let made = MadeListeners()
        let listener = listener(f, bind: ["127.0.0.1", "127.0.0.1"], made: made)
        await listener.start()
        #expect(made.count == 1)
        #expect(await listener.status.listening.count == 1)
        await listener.stop()
        await f.finish()
    }

    @Test func portAlreadyTakenIsReportedAndRetriedUntilItFrees() async throws {
        let f = try await RemoteFixture()
        let blocker = WebSocketListener(host: "127.0.0.1", port: 0)
        let taken = try await blocker.start()
        let made = MadeListeners()
        let listener = listener(f, port: taken, made: made)
        await listener.start()
        let failure = try #require(await listener.status.failure)
        #expect(failure.contains("127.0.0.1:\(taken)"))
        #expect(await listener.status.listening.isEmpty)
        #expect(await listener.boundPorts.isEmpty)
        // Retried with backoff while it stays taken.
        #expect(await pollUntil { made.count >= 3 })
        blocker.stop()
        // Recovery: bound on the same port, failure cleared.
        #expect(await pollUntil { await listener.boundPorts == [taken] })
        #expect(await listener.status == RemoteStatus(enabled: true, listening: ["127.0.0.1:\(taken)"], failure: nil, connections: 0, invitationOnly: false))
        await listener.stop()
        await f.finish()
    }

    @Test func oneBadAddressDoesNotStopTheGoodOne() async throws {
        let f = try await RemoteFixture()
        // The bad address never binds (its listener throws), whatever this Mac's interfaces are.
        let made = MadeListeners { address, _ in address == "192.0.2.1" ? .unbindable : .real }
        let listener = listener(f, bind: ["192.0.2.1", "127.0.0.1"], made: made, backoff: [.seconds(30)])
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let status = await listener.status
        #expect(status.listening == ["127.0.0.1:\(port)"])
        #expect(status.failure?.contains("192.0.2.1") == true)
        // The good address serves.
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        await listener.stop()
        await f.finish()
    }

    @Test(arguments: [false, true])
    func listenerFailureAfterReadyIsReportedThenRebound(viaWaiting: Bool) async throws {
        let f = try await RemoteFixture()
        // The rebind is held on a gate, so the failure is observed before it lands.
        let rebind = Gate()
        let made = MadeListeners { _, index in index == 1 ? .gated(rebind) : .real }
        let listener = listener(f, made: made)
        await listener.start()
        let first = try #require(made.all.first)
        let firstPort = try #require(await listener.boundPorts.first)
        if viaWaiting { first.inner.simulateWaitingForTesting() } else { first.inner.cancelListenerForTesting() }

        #expect(await pollUntil { await listener.status.failure != nil && rebind.entered == 1 })
        let failed = await listener.status
        #expect(failed.listening.isEmpty)
        #expect(failed.failure?.contains("127.0.0.1:\(firstPort)") == true)
        #expect(failed.failure?.contains("stopped unexpectedly") == true)

        rebind.open()
        #expect(await pollUntil {
            let failure = await listener.status.failure
            let ports = await listener.boundPorts
            return failure == nil && !ports.isEmpty
        })
        #expect(made.count == 2)
        let port = try #require(await listener.boundPorts.first)
        #expect(await listener.status.listening == ["127.0.0.1:\(port)"])
        // The rebound listener serves.
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        await listener.stop()
        await f.finish()
    }

    @Test func stopEndsRetries() async throws {
        let f = try await RemoteFixture()
        let blocker = WebSocketListener(host: "127.0.0.1", port: 0)
        let taken = try await blocker.start()
        defer { blocker.stop() }
        let made = MadeListeners()
        let listener = listener(f, port: taken, made: made, backoff: [.milliseconds(10)])
        await listener.start()
        #expect(await pollUntil { made.count >= 2 })
        await listener.stop()
        let after = made.count
        // stop() awaited every task it ran: nothing is left to call makeListener again.
        #expect(listener.liveTaskCount == 0)
        #expect(made.count == after)
        #expect(await listener.status.listening.isEmpty)
        await f.finish()
    }

    @Test func stopDuringAPendingRebindNeverBinds() async throws {
        let f = try await RemoteFixture()
        let made = MadeListeners()
        // A rebind that would only come long after the test's time limit: stop() returning at all shows it cancelled it.
        let listener = listener(f, made: made, backoff: [.seconds(3600)])
        await listener.start()
        try #require(made.all.first).inner.cancelListenerForTesting()
        #expect(await pollUntil { await listener.status.failure != nil })
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        #expect(made.count == 1)
        #expect(await listener.boundPorts.isEmpty)
        await f.finish()
    }

    @Test func stopClosesLiveRemoteConnectionsAndFreesThePort() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        let local = try await f.local()

        await listener.stop()
        #expect(await peer.closes())
        #expect(await portIsFree(port))
        #expect(await pollUntil { await listener.status == RemoteStatus(enabled: true, listening: [], failure: nil, connections: 0, invitationOnly: false) })
        // Local connections are untouched.
        #expect(try await local.request(.deviceList) == .devices(await f.devices.all()))
        // Final: a later start binds nothing.
        await listener.start()
        #expect(await listener.boundPorts.isEmpty)
        await f.finish()
    }

    @Test func stopCancelsTheOpenInvitation() async throws {
        let f = try await RemoteFixture(listening: nil)
        let listener = listener(f)
        await listener.start()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()
        await listener.stop()
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        #expect(await f.remote.status().invitation == nil)
        await f.finish()
    }

    @Test func secondStartIsHarmless() async throws {
        let f = try await RemoteFixture()
        let made = MadeListeners()
        let listener = listener(f, made: made)
        async let first: Void = listener.start()
        async let second: Void = listener.start()
        _ = await (first, second)
        await listener.start()
        #expect(made.count == 1)
        #expect(await listener.boundPorts.count == 1)
        // One pump and one watcher; no second bind attempt left behind.
        #expect(listener.liveTaskCount == 2)
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }

    @Test func stopDuringAnInFlightBindStopsItAndFreesThePort() async throws {
        let f = try await RemoteFixture()
        let gate = Gate()
        let made = MadeListeners { _, _ in .gated(gate) }
        let listener = listener(f, made: made)
        let starting = Task { await listener.start() }
        // The listener bound its port and its start() is held.
        #expect(await pollUntil { gate.entered == 1 })
        let port = try #require(made.all.first?.boundPort)

        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        #expect(await portIsFree(port))
        #expect(await listener.boundPorts.isEmpty)
        #expect(await listener.status == RemoteStatus(enabled: true, listening: [], failure: nil, connections: 0, invitationOnly: false))
        await starting.value
        #expect(made.count == 1)
        await f.finish()
    }

    @Test func goodAddressFailingWhileABadOneRetriesKeepsBothInStatus() async throws {
        let f = try await RemoteFixture()
        let rebind = Gate()
        let made = MadeListeners { address, index in
            if address == "192.0.2.1" { return .unbindable }
            return index == 1 ? .gated(rebind) : .real
        }
        let listener = listener(f, bind: ["192.0.2.1", "127.0.0.1"], made: made, backoff: [.milliseconds(20)])
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        var status = await listener.status
        #expect(status.listening == ["127.0.0.1:\(port)"])
        #expect(status.failure?.contains("192.0.2.1") == true)
        #expect(status.failure?.contains("127.0.0.1") == false)
        #expect(await pollUntil { made.count(for: "192.0.2.1") >= 3 })

        // The good address fails after ready; its rebind is held on the gate.
        try #require(made.all(for: "127.0.0.1").first).inner.cancelListenerForTesting()
        #expect(await pollUntil {
            await listener.status.failure?.contains("stopped unexpectedly") == true && rebind.entered == 1
        })
        status = await listener.status
        #expect(status.listening.isEmpty)
        #expect(status.failure?.contains("127.0.0.1:\(port)") == true)
        #expect(status.failure?.contains("192.0.2.1") == true)

        // Recovery: the good address is listed again, only the bad one is still failing (and still retried).
        rebind.open()
        #expect(await pollUntil { await listener.boundPorts.count == 1 })
        let newPort = try #require(await listener.boundPorts.first)
        let retried = made.count(for: "192.0.2.1")
        #expect(await pollUntil { made.count(for: "192.0.2.1") > retried })
        status = await listener.status
        #expect(status.listening == ["127.0.0.1:\(newPort)"])
        #expect(status.failure?.contains("192.0.2.1") == true)
        #expect(status.failure?.contains("127.0.0.1") == false)
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }

    @Test func aStaleListenerSnapshotNeverOverwritesANewerOne() async throws {
        let f = try await RemoteFixture()
        await f.remote.recordListener(listening: ["127.0.0.1:2"], failure: nil, sequence: 2)
        // Older, landing late: dropped.
        await f.remote.recordListener(listening: ["127.0.0.1:1"], failure: "old", sequence: 1)
        // Same number: dropped too.
        await f.remote.recordListener(listening: [], failure: "dup", sequence: 2)
        var status = await f.remote.status()
        #expect(status.listening == ["127.0.0.1:2"])
        #expect(status.failure == nil)
        await f.remote.recordListener(listening: [], failure: "new", sequence: 3)
        status = await f.remote.status()
        #expect(status.listening.isEmpty)
        #expect(status.failure == "new")
        await f.finish()
    }
}
