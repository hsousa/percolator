import Foundation
import CryptoKit
import Network
import Synchronization
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct LinkLivenessTests {
    @Test func staysAliveWhileSomethingIsHeardEveryInterval() {
        var liveness = LinkLiveness()
        for _ in 0..<20 {
            liveness.heard()
            #expect(liveness.tick(readerHeldUp: false) == .ping)
        }
    }

    @Test func isDeadAfterTwoSilentIntervals() {
        var liveness = LinkLiveness()
        #expect(liveness.tick(readerHeldUp: false) == .ping) // a fresh link counts as just heard
        #expect(liveness.tick(readerHeldUp: false) == .ping) // one silent interval
        #expect(liveness.tick(readerHeldUp: false) == .dead) // two
    }

    @Test func hearingSomethingRestartsTheCount() {
        var liveness = LinkLiveness()
        _ = liveness.tick(readerHeldUp: false)
        _ = liveness.tick(readerHeldUp: false)
        liveness.heard()
        #expect(liveness.tick(readerHeldUp: false) == .ping)
        #expect(liveness.tick(readerHeldUp: false) == .ping)
        #expect(liveness.tick(readerHeldUp: false) == .dead)
    }

    @Test func aReaderHeldUpByUsIsNeverSilence() {
        var liveness = LinkLiveness()
        _ = liveness.tick(readerHeldUp: false)
        for _ in 0..<10 { #expect(liveness.tick(readerHeldUp: true) == .ping) }
        // Resumed: the deadline starts over, two more silent intervals are needed.
        #expect(liveness.tick(readerHeldUp: false) == .ping)
        #expect(liveness.tick(readerHeldUp: false) == .ping)
        #expect(liveness.tick(readerHeldUp: false) == .dead)
    }

    /// #1196: a suspended phone can't answer; while silence is tolerated it never kills the link, and once it isn't the
    /// deadline starts over (two more silent intervals).
    @Test func toleratedSilenceNeverKillsAndTheDeadlineStartsOverAfter() {
        var liveness = LinkLiveness()
        _ = liveness.tick(readerHeldUp: false)
        liveness.toleratesSilence = true
        for _ in 0..<40 { #expect(liveness.tick(readerHeldUp: false) == .ping) }
        liveness.toleratesSilence = false
        #expect(liveness.tick(readerHeldUp: false) == .ping)
        #expect(liveness.tick(readerHeldUp: false) == .ping)
        #expect(liveness.tick(readerHeldUp: false) == .dead)
    }
}

/// A peer that completes the WebSocket upgrade and then answers nothing: its Network stack never replies to pings.
private final class SilentPeer: @unchecked Sendable {
    let listener: NWListener
    private let queue = DispatchQueue(label: "test.silent-peer")
    private let held = Held()

    private final class Held: @unchecked Sendable {
        private let lock = NSLock()
        private var connections: [NWConnection] = []
        func add(_ connection: NWConnection) { lock.withLock { connections.append(connection) } }
        func cancelAll() { lock.withLock { connections.forEach { $0.cancel() } } }
    }

    init() throws {
        let parameters = WebSocketTransport.parameters(tls: false, headers: [:])
        if let ws = parameters.defaultProtocolStack.applicationProtocols.first as? NWProtocolWebSocket.Options { ws.autoReplyPing = false }
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let held = held
        let queue = queue
        listener.newConnectionHandler = { connection in
            held.add(connection)
            connection.start(queue: queue)
        }
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<UInt16, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if once.claim() { done.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error), .waiting(let error): if once.claim() { done.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        held.cancelAll()
        listener.cancel()
    }
}

@Suite(.timeLimit(.minutes(1))) struct WebSocketLivenessTests {
    private let probe = Frame(kind: .control, payload: Data("x".utf8))

    /// A transport dialled to a listener-side transport that answers pings (it reads, so Network replies).
    private func answeringPair(clock: ManualClock) async throws -> (client: WebSocketTransport, server: WebSocketTransport, listener: WebSocketListener) {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        async let client = WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!, clock: clock)
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        try await server.start()
        server.handshakeCompleted()
        server.admit()
        return (try await client, server, listener)
    }

    private func silentPair(clock: ManualClock) async throws -> (client: WebSocketTransport, peer: SilentPeer) {
        let peer = try SilentPeer()
        let port = try await peer.start()
        return (try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!, clock: clock), peer)
    }

    /// The error the stream ends with.
    private func endError(of transport: WebSocketTransport) async -> (any Error)? {
        do {
            for try await _ in transport.frames {}
            return nil
        } catch {
            return error
        }
    }

    @Test func aSilentPeerEndsTheLinkAfterThreeIntervals() async throws {
        let clock = ManualClock()
        let (client, peer) = try await silentPair(clock: clock)
        defer { peer.stop() }
        await clock.waitForSleepers()
        clock.advance(by: LinkLiveness.interval)
        await clock.waitForSleepers()
        clock.advance(by: LinkLiveness.interval)
        await clock.waitForSleepers()
        // Two intervals in: still up.
        try await client.send(probe)
        clock.advance(by: LinkLiveness.interval)
        #expect(await endError(of: client) as? WebSocketTransportError == .silent)
        await #expect(throws: (any Error).self) { try await client.send(probe) }
    }

    /// #1196: told to tolerate silence (a backgrounded phone), the transport outlives a silent peer; turned off, it ends
    /// after the usual silent intervals.
    @Test func toleratedSilenceKeepsTheLinkUpUntilTurnedOff() async throws {
        let clock = ManualClock()
        let (client, peer) = try await silentPair(clock: clock)
        defer { peer.stop() }
        client.tolerateSilence(true)
        await clock.waitForSleepers()
        for _ in 0..<6 {
            clock.advance(by: LinkLiveness.interval)
            await clock.waitForSleepers()
        }
        try await client.send(probe)
        client.tolerateSilence(false)
        for _ in 0..<2 {
            clock.advance(by: LinkLiveness.interval)
            await clock.waitForSleepers()
        }
        try await client.send(probe)
        clock.advance(by: LinkLiveness.interval)
        #expect(await endError(of: client) as? WebSocketTransportError == .silent)
    }

    @Test func anAnsweringPeerKeepsTheLinkUp() async throws {
        let clock = ManualClock()
        let (client, server, listener) = try await answeringPair(clock: clock)
        defer {
            client.cancel()
            server.cancel()
            listener.stop()
        }
        await clock.waitForSleepers()
        for _ in 0..<5 {
            let before = client.heardCount
            clock.advance(by: LinkLiveness.interval)
            await clock.waitForSleepers()
            #expect(await waitFor { client.heardCount > before })
        }
        try await client.send(probe)
    }

    @Test func aMessageCountsAsLifeLikeAPong() async throws {
        let clock = ManualClock()
        let (client, peer) = try await silentPair(clock: clock)
        defer { peer.stop() }
        await clock.waitForSleepers()
        for _ in 0..<2 {
            clock.advance(by: LinkLiveness.interval)
            await clock.waitForSleepers()
        }
        client.noteHeard()
        clock.advance(by: LinkLiveness.interval)
        await clock.waitForSleepers()
        // The count restarted: one more silent interval is survivable.
        try await client.send(probe)
    }

    @Test func checkAliveIsTrueWhenThePeerAnswers() async throws {
        let clock = ManualClock()
        let (client, server, listener) = try await answeringPair(clock: clock)
        defer {
            client.cancel()
            server.cancel()
            listener.stop()
        }
        #expect(await client.checkAlive())
        try await client.send(probe)
    }

    /// A caller that gives up learned nothing: the link is not declared dead.
    @Test func aCancelledCheckSaysAliveAndLeavesTheLinkUp() async throws {
        let clock = ManualClock()
        let (client, peer) = try await silentPair(clock: clock)
        defer { peer.stop() }
        await clock.waitForSleepers()
        let check = Task { await client.checkAlive() }
        await clock.waitForSleepers(2)
        check.cancel()
        #expect(await check.value)
        try await client.send(probe)
    }

    @Test func checkAliveIsFalseAndEndsTheLinkWhenNothingAnswers() async throws {
        let clock = ManualClock()
        let (client, peer) = try await silentPair(clock: clock)
        defer { peer.stop() }
        await clock.waitForSleepers()
        async let alive = client.checkAlive()
        await clock.waitForSleepers(2) // the watchdog's interval and the check's deadline
        clock.advance(by: LinkLiveness.probeDeadline)
        #expect(await alive == false)
        #expect(await endError(of: client) as? WebSocketTransportError == .silent)
    }
}

/// A base transport that answers `checkAlive` as told.
private struct CheckedBase: FrameTransport {
    let inner: MemoryTransport
    let alive: Bool
    let tolerated = ToleratedLog()
    var frames: AsyncThrowingStream<Frame, any Error> { inner.frames }
    func start() async throws { try await inner.start() }
    func send(_ frame: Frame) async throws { try await inner.send(frame) }
    func cancel() { inner.cancel() }
    func checkAlive() async -> Bool { alive }
    func tolerateSilence(_ tolerated: Bool) { self.tolerated.values.withLock { $0.append(tolerated) } }
}

private final class ToleratedLog: Sendable {
    let values = Mutex<[Bool]>([])
}

@Suite(.timeLimit(.minutes(1))) struct CheckAliveForwardingTests {
    @Test func aTransportThatCantGoSilentIsAlive() async {
        let (a, _) = MemoryTransport.pair()
        #expect(await a.checkAlive())
    }

    @Test func secureTransportAsksItsBase() async {
        let (a, _) = MemoryTransport.pair()
        let dead = SecureTransport(base: CheckedBase(inner: a, alive: false), role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
        #expect(await dead.checkAlive() == false)
        let (b, _) = MemoryTransport.pair()
        let live = SecureTransport(base: CheckedBase(inner: b, alive: true), role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
        #expect(await live.checkAlive())
    }

    @Test func secureTransportForwardsToleratedSilenceToItsBase() {
        let (a, _) = MemoryTransport.pair()
        let base = CheckedBase(inner: a, alive: true)
        let secure = SecureTransport(base: base, role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
        secure.tolerateSilence(true)
        secure.tolerateSilence(false)
        #expect(base.tolerated.values.withLock { $0 } == [true, false])
    }

    /// Transports that can't go silent ignore the tolerance (the protocol's default).
    @Test func aTransportThatCantGoSilentIgnoresTolerance() async {
        let (a, _) = MemoryTransport.pair()
        a.tolerateSilence(true)
        #expect(await a.checkAlive())
    }

    @Test func anEndedWebSocketTransportIsNotAlive() async throws {
        let clock = ManualClock()
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        defer { listener.stop() }
        let client = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!, clock: clock)
        client.cancel()
        #expect(await client.checkAlive() == false)
    }
}
