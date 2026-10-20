import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

private struct DeadlineExceeded: Error {}

/// Runs `operation`, failing with `DeadlineExceeded` if it takes longer than `seconds` (a bounded wait, not a sleep).
private func within<T: Sendable>(
    _ seconds: Double = 10, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await operation() }
        group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let value = first else { throw DeadlineExceeded() }
        return value
    }
}

/// Every frame `transport` delivers until its stream ends, and the error it ended with (nil for a clean end).
private func drain(_ transport: SecureTransport) async throws -> (frames: [Frame], error: SecureTransportError?) {
    try await within {
        var frames: [Frame] = []
        do {
            for try await frame in transport.frames { frames.append(frame) }
            return (frames, nil)
        } catch let error as SecureTransportError {
            return (frames, error)
        }
    }
}

private func receive(_ transport: SecureTransport, count: Int) async throws -> [Frame] {
    try await within {
        var out: [Frame] = []
        var iterator = transport.frames.makeAsyncIterator()
        while out.count < count, let frame = try await iterator.next() { out.append(frame) }
        return out
    }
}

/// Like `drain`, but returns whatever error ended the stream (base errors pass through unchanged).
private func drainAny(_ transport: SecureTransport) async throws -> (frames: [Frame], error: (any Error)?) {
    try await within {
        var frames: [Frame] = []
        do {
            for try await frame in transport.frames { frames.append(frame) }
            return (frames, nil)
        } catch {
            return (frames, error)
        }
    }
}

/// Whatever `start()` threw, or nil on success.
private func startError(_ transport: SecureTransport) async throws -> (any Error)? {
    try await within {
        do {
            try await transport.start()
            return nil
        } catch {
            return error
        }
    }
}

/// A failure of the base transport itself.
private struct BaseFailure: Error, Equatable {}

/// Result of `start()`: nil on success, else the `SecureTransportError` it threw.
private func startResult(_ transport: SecureTransport) async throws -> SecureTransportError? {
    try await within {
        do {
            try await transport.start()
            return nil
        } catch let error as SecureTransportError {
            return error
        }
    }
}

private struct Link {
    let client: SecureTransport
    let server: SecureTransport
    let clientBase: MemoryTransport
    let serverBase: MemoryTransport
    let clientKey = Curve25519.KeyAgreement.PrivateKey()
    let serverKey = Curve25519.KeyAgreement.PrivateKey()

    init(timeout: Duration = .seconds(10), serverFrameCapacity: Int = FramedConnection.defaultFrameCapacity) {
        (clientBase, serverBase) = MemoryTransport.pair()
        client = SecureTransport(base: clientBase, role: .initiator, staticKey: clientKey, handshakeTimeout: timeout)
        server = SecureTransport(
            base: serverBase, role: .responder, staticKey: serverKey, handshakeTimeout: timeout,
            frameCapacity: serverFrameCapacity
        )
    }

    /// Runs the handshake on both ends.
    func start() async throws {
        let (client, server) = (client, server)
        try await within {
            async let a: Void = client.start()
            async let b: Void = server.start()
            _ = try await (a, b)
        }
    }

    func cancel() {
        client.cancel()
        server.cancel()
    }
}

private func flipBit(_ frame: Frame, at offset: Int = 0) -> Frame {
    var payload = frame.payload
    payload[payload.startIndex + offset] ^= 0x01
    return Frame(kind: frame.kind, payload: payload)
}

@Suite(.timeLimit(.minutes(1))) struct SecureTransportTests {
    @Test func handshakeAuthenticatesBothSidesAndFramesRoundTrip() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()

        #expect(link.client.peerStaticKey?.rawRepresentation == link.serverKey.publicKey.rawRepresentation)
        #expect(link.server.peerStaticKey?.rawRepresentation == link.clientKey.publicKey.rawRepresentation)
        let hash = try #require(link.client.handshakeHash)
        #expect(hash.count == 32)
        #expect(link.server.handshakeHash == hash)

        let mixed = [Frame(kind: .control, payload: Data("{\"type\":\"hello\"}".utf8)), Frame(kind: .data, payload: Data())]
        for frame in mixed { try await link.client.send(frame) }
        #expect(try await receive(link.server, count: 2) == mixed)

        let many = (0..<300).map { Frame(kind: $0 % 2 == 0 ? .data : .control, payload: Data("frame \($0)".utf8)) }
        for frame in many { try await link.server.send(frame) }
        #expect(try await receive(link.client, count: many.count) == many)
    }

    @Test func concurrentSendsArriveDecryptable() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        let client = link.client
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask { try await client.send(Frame(kind: .data, payload: Data("\(index)".utf8))) }
            }
            try await group.waitForAll()
        }
        let received = try await receive(link.server, count: 50)
        #expect(Set(received.map { String(decoding: $0.payload, as: UTF8.self) }) == Set((0..<50).map { "\($0)" }))
    }

    @Test func repeatedAndConcurrentStartRunOneHandshake() async throws {
        let link = Link()
        defer { link.cancel() }
        let client = link.client
        try await within {
            async let a: Void = client.start()
            async let b: Void = client.start()
            async let c: Void = link.server.start()
            _ = try await (a, b, c)
        }
        try await client.start()
        #expect(link.clientBase.startCount == 1)
        #expect(link.clientBase.sent.count == 2)
        try await client.send(Frame(kind: .data, payload: Data("ok".utf8)))
        #expect(try await receive(link.server, count: 1) == [Frame(kind: .data, payload: Data("ok".utf8))])
    }

    @Test func wireCarriesOnlyCiphertextDataFrames() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        let marker = Data("PLAINTEXT-MARKER-7f3a".utf8)
        try await link.client.send(Frame(kind: .control, payload: marker))
        try await link.server.send(Frame(kind: .control, payload: marker))
        _ = try await receive(link.server, count: 1)
        _ = try await receive(link.client, count: 1)

        for frame in link.clientBase.sent + link.serverBase.sent {
            #expect(frame.kind == .data)
            #expect(frame.payload.range(of: marker) == nil)
        }
        // Ciphertext = tag byte + payload + 16-byte tag; the frame kind is inside it.
        #expect(link.clientBase.sent.last?.payload.count == 1 + marker.count + 16)
    }

    @Test func sendBeforeStartThrowsAndSendsNothing() async throws {
        let link = Link()
        defer { link.cancel() }
        await #expect(throws: SecureTransportError.notEstablished) {
            try await link.client.send(Frame(kind: .control, payload: Data("secret".utf8)))
        }
        #expect(link.clientBase.sent.isEmpty)
    }

    @Test func tamperedHandshakeMessageFailsBothSides() async throws {
        let link = Link()
        defer { link.cancel() }
        // The responder's message carries its encrypted static key; flip a bit in it.
        link.serverBase.setOutgoing { index, frame in [index == 0 ? flipBit(frame, at: 40) : frame] }
        async let client = startResult(link.client)
        async let server = startResult(link.server)
        #expect(try await client == .decryptionFailed)
        #expect(try await server == .handshakeIncomplete)
        #expect(link.clientBase.isCancelled)
        #expect(try await drain(link.client).error == .decryptionFailed)
        #expect(link.clientBase.sent.count == 1)
    }

    @Test func tamperedTransportFrameFails() async throws {
        let link = Link()
        defer { link.cancel() }
        link.clientBase.setOutgoing { index, frame in [index == 3 ? flipBit(frame, at: 5) : frame] }
        try await link.start()
        try await link.client.send(Frame(kind: .data, payload: Data("first".utf8)))
        try await link.client.send(Frame(kind: .data, payload: Data("second".utf8)))
        let outcome = try await drain(link.server)
        #expect(outcome.frames == [Frame(kind: .data, payload: Data("first".utf8))])
        #expect(outcome.error == .decryptionFailed)
        #expect(link.serverBase.isCancelled)
        try await within { await link.server.waitForTasks() }
    }

    @Test func replayedTransportFrameFails() async throws {
        let link = Link()
        defer { link.cancel() }
        link.clientBase.setOutgoing { index, frame in index == 2 ? [frame, frame] : [frame] }
        try await link.start()
        try await link.client.send(Frame(kind: .data, payload: Data("once".utf8)))
        let outcome = try await drain(link.server)
        #expect(outcome.frames == [Frame(kind: .data, payload: Data("once".utf8))])
        #expect(outcome.error == .decryptionFailed)
    }

    @Test func reorderedTransportFramesFail() async throws {
        let link = Link()
        defer { link.cancel() }
        link.clientBase.setOutgoing { index, frame in index >= 2 ? [] : [frame] }
        try await link.start()
        try await link.client.send(Frame(kind: .data, payload: Data("one".utf8)))
        try await link.client.send(Frame(kind: .data, payload: Data("two".utf8)))
        let sent = link.clientBase.sent
        link.serverBase.inject(sent[3])
        link.serverBase.inject(sent[2])
        let outcome = try await drain(link.server)
        #expect(outcome.frames.isEmpty)
        #expect(outcome.error == .decryptionFailed)
    }

    @Test func truncatedTransportFrameFails() async throws {
        let link = Link()
        defer { link.cancel() }
        link.clientBase.setOutgoing { index, frame in
            index == 2 ? [Frame(kind: frame.kind, payload: frame.payload.dropLast())] : [frame]
        }
        try await link.start()
        try await link.client.send(Frame(kind: .data, payload: Data("cut".utf8)))
        #expect(try await drain(link.server).error == .decryptionFailed)
    }

    @Test func streamEndingMidHandshakeFails() async throws {
        let link = Link()
        defer { link.cancel() }
        // Responder: nothing arrives. Initiator: its first message goes out, then the link closes.
        link.serverBase.finishIncoming()
        #expect(try await startResult(link.server) == .handshakeIncomplete)
        #expect(link.serverBase.isCancelled)

        let other = Link()
        defer { other.cancel() }
        async let client = startResult(other.client)
        try await within { await other.clientBase.waitUntilSent(atLeast: 1) }
        other.clientBase.finishIncoming()
        #expect(try await client == .handshakeIncomplete)
        #expect(try await drain(other.client).error == .handshakeIncomplete)
    }

    @Test func streamEndingAfterHandshakeFinishesCleanly() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        try await link.client.send(Frame(kind: .data, payload: Data("last".utf8)))
        link.client.cancel()
        let outcome = try await drain(link.server)
        #expect(outcome.frames == [Frame(kind: .data, payload: Data("last".utf8))])
        #expect(outcome.error == nil)
    }

    @Test func sendNonceExhaustionFailsTheChannel() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        link.client.setSendNonceForTesting(UInt64.max)
        await #expect(throws: SecureTransportError.nonceExhausted) {
            try await link.client.send(Frame(kind: .data, payload: Data()))
        }
        #expect(link.clientBase.isCancelled)
        #expect(link.clientBase.sent.count == 2)
        #expect(try await drain(link.client).error == .nonceExhausted)
        try await within { await link.client.waitForTasks() }
    }

    @Test func handshakeTimesOut() async throws {
        let link = Link(timeout: .milliseconds(100))
        defer { link.cancel() }
        // The responder never runs.
        #expect(try await startResult(link.client) == .handshakeTimeout)
        #expect(link.clientBase.isCancelled)
        #expect(try await drain(link.client).error == .handshakeTimeout)
        try await within { await link.client.waitForTasks() }
    }

    @Test func oversizeHandshakeMessageFails() async throws {
        let link = Link()
        defer { link.cancel() }
        link.serverBase.inject(Frame(kind: .data, payload: Data(count: SecureTransport.maxHandshakeMessageLength + 1)))
        #expect(try await startResult(link.server) == .handshakeMessageTooLarge(SecureTransport.maxHandshakeMessageLength + 1))
        #expect(link.serverBase.isCancelled)
        #expect(link.serverBase.sent.isEmpty)
    }

    @Test(arguments: [5, 33, 1024])
    func garbageHandshakeMessageFails(length: Int) async throws {
        let link = Link()
        defer { link.cancel() }
        link.serverBase.inject(Frame(kind: .data, payload: Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })))
        #expect(try await startResult(link.server) == .malformedHandshake)
        #expect(link.serverBase.sent.isEmpty)
    }

    @Test func garbageResponderMessageFailsDecryption() async throws {
        let link = Link()
        defer { link.cancel() }
        async let client = startResult(link.client)
        try await within { await link.clientBase.waitUntilSent(atLeast: 1) }
        link.clientBase.inject(Frame(kind: .data, payload: Data(repeating: 0x42, count: 96)))
        #expect(try await client == .decryptionFailed)
    }

    @Test func controlFrameDuringHandshakeFails() async throws {
        let link = Link()
        defer { link.cancel() }
        link.serverBase.inject(Frame(kind: .control, payload: Data("{}".utf8)))
        #expect(try await startResult(link.server) == .unexpectedFrameKind(.control))
        #expect(link.serverBase.isCancelled)
    }

    @Test func controlFrameAfterHandshakeFails() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        link.serverBase.inject(Frame(kind: .control, payload: Data("{}".utf8)))
        #expect(try await drain(link.server).error == .unexpectedFrameKind(.control))
    }

    @Test func cancelFinishesFramesAndCancelsBase() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        link.client.cancel()
        let outcome = try await drain(link.client)
        #expect(outcome.frames.isEmpty && outcome.error == nil)
        #expect(link.clientBase.isCancelled)
        try await within { await link.client.waitForTasks() }
        await #expect(throws: SecureTransportError.cancelled) {
            try await link.client.send(Frame(kind: .data, payload: Data()))
        }
    }

    @Test func cancelBeforeStartFailsStart() async throws {
        let link = Link()
        link.client.cancel()
        #expect(try await startResult(link.client) == .cancelled)
        #expect(link.clientBase.isCancelled)
        #expect(link.clientBase.startCount == 0)
    }

    @Test func cancelDuringHandshakeFailsStart() async throws {
        let link = Link()
        defer { link.cancel() }
        async let client = startResult(link.client)
        try await within { await link.clientBase.waitUntilSent(atLeast: 1) }
        link.client.cancel()
        #expect(try await client == .cancelled)
        try await within { await link.client.waitForTasks() }
    }

    @Test func oversizeSendThrowsAndLargestFits() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        // The would-be wire length: tag byte + inner tag byte + payload + 16-byte tag.
        await #expect(throws: FrameError.frameTooLarge(FrameCodec.maxFrameLength + 1)) {
            try await link.client.send(Frame(kind: .data, payload: Data(count: SecureTransport.maxPayloadLength + 1)))
        }
        #expect(link.clientBase.sent.count == 2)
        let largest = Frame(kind: .data, payload: Data(repeating: 0x5A, count: SecureTransport.maxPayloadLength))
        try await link.client.send(largest)
        #expect(link.clientBase.sent.last.map { 1 + $0.payload.count } == FrameCodec.maxFrameLength)
        #expect(try await receive(link.server, count: 1) == [largest])
    }
    @Test func timeoutAfterEstablishLeavesChannelUsable() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        // The timer's own path, as if its sleep returned just after `.ready` was set.
        link.client.handshakeTimerFired()
        link.server.handshakeTimerFired()
        try await link.client.start()
        #expect(!link.clientBase.isCancelled)
        try await link.client.send(Frame(kind: .data, payload: Data("still up".utf8)))
        #expect(try await receive(link.server, count: 1) == [Frame(kind: .data, payload: Data("still up".utf8))])
        try await link.server.send(Frame(kind: .data, payload: Data("back".utf8)))
        #expect(try await receive(link.client, count: 1) == [Frame(kind: .data, payload: Data("back".utf8))])
    }

    @Test func timerFiringDuringHandshakeStillFails() async throws {
        let link = Link()
        defer { link.cancel() }
        async let client = startResult(link.client)
        try await within { await link.clientBase.waitUntilSent(atLeast: 1) }
        link.client.handshakeTimerFired()
        #expect(try await client == .handshakeTimeout)
    }

    @Test func receiveNonceExhaustionFailsTheChannel() async throws {
        let link = Link()
        defer { link.cancel() }
        link.server.setReceiveNonceForTesting(UInt64.max)
        try await link.start()
        try await link.client.send(Frame(kind: .data, payload: Data("one".utf8)))
        let outcome = try await drain(link.server)
        #expect(outcome.frames.isEmpty)
        #expect(outcome.error == .nonceExhausted)
        #expect(link.serverBase.isCancelled)
        try await within { await link.server.waitForTasks() }
    }

    @Test func baseErrorMidHandshakePassesThrough() async throws {
        let link = Link()
        defer { link.cancel() }
        link.serverBase.finishIncoming(throwing: BaseFailure())
        #expect(try await startError(link.server) as? BaseFailure == BaseFailure())
        #expect(try await drainAny(link.server).error as? BaseFailure == BaseFailure())
        #expect(link.serverBase.isCancelled)
    }

    @Test func baseErrorAfterHandshakePassesThrough() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        link.serverBase.finishIncoming(throwing: BaseFailure())
        let outcome = try await drainAny(link.server)
        #expect(outcome.frames.isEmpty)
        #expect(outcome.error as? BaseFailure == BaseFailure())
        #expect(link.serverBase.isCancelled)
        await #expect(throws: BaseFailure.self) { try await link.server.send(Frame(kind: .data, payload: Data())) }
    }

    @Test func receiveBufferOverflowFailsTheChannel() async throws {
        let link = Link(serverFrameCapacity: 1)
        defer { link.cancel() }
        try await link.start()
        for index in 0..<3 { try await link.client.send(Frame(kind: .data, payload: Data("\(index)".utf8))) }
        // Nothing consumes `frames`: the second frame overflows the one-frame buffer.
        try await within { await link.server.waitForTasks() }
        #expect(link.serverBase.isCancelled)
        let outcome = try await drainAny(link.server)
        #expect(outcome.frames == [Frame(kind: .data, payload: Data("0".utf8))])
        #expect(outcome.error as? FramedConnectionError == .receiveBufferOverflow)
    }

    @Test func baseSendFailureAfterEncryptionFailsTheChannel() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        link.clientBase.failSends(with: BaseFailure())
        await #expect(throws: BaseFailure.self) { try await link.client.send(Frame(kind: .data, payload: Data("x".utf8))) }
        // The nonce is spent: the channel is dead rather than desynchronised.
        #expect(link.clientBase.isCancelled)
        #expect(try await drainAny(link.client).error as? BaseFailure == BaseFailure())
        await #expect(throws: BaseFailure.self) { try await link.client.send(Frame(kind: .data, payload: Data("y".utf8))) }
    }

    @Test func sendAndStartAfterPeerCloseThrowClosed() async throws {
        let link = Link()
        defer { link.cancel() }
        try await link.start()
        link.client.cancel()
        #expect(try await drain(link.server).error == nil)
        await #expect(throws: SecureTransportError.closed) { try await link.server.send(Frame(kind: .data, payload: Data())) }
        #expect(try await startResult(link.server) == .closed)
    }

    @Test func cancelledStartCallerReturnsPromptlyAndChannelLives() async throws {
        let link = Link()
        defer { link.cancel() }
        let client = link.client
        let waiter = Task { try await client.start() }
        try await within { await link.clientBase.waitUntilSent(atLeast: 1) }
        waiter.cancel()
        let result = try await within(2) { await waiter.result }
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(!link.clientBase.isCancelled)
        // The handshake goes on for everyone else.
        try await link.start()
        try await client.send(Frame(kind: .data, payload: Data("after".utf8)))
        #expect(try await receive(link.server, count: 1) == [Frame(kind: .data, payload: Data("after".utf8))])
    }

    @Test func startCancelledBeforeCallingThrowsCancellation() async throws {
        let link = Link()
        defer { link.cancel() }
        let client = link.client
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await client.start()
        }
        let result = try await within(2) { await waiter.result }
        #expect(throws: CancellationError.self) { try result.get() }
    }

    @Test(arguments: [Data(count: 32), Data([1] + [UInt8](repeating: 0, count: 31))])
    func lowOrderEphemeralIsRejected(ephemeral: Data) async throws {
        let link = Link()
        defer { link.cancel() }
        // A well-formed commitment, so the low-order key is what fails.
        link.serverBase.inject(Frame(kind: .data, payload: ephemeral + Data(count: 32)))
        #expect(try await startResult(link.server) == .malformedHandshake)
        #expect(link.serverBase.sent.isEmpty)
    }
}

/// The initiator's nonce commitment (#162): `SHA256(n)` in message 1, `n` in message 3, message 2 empty.
@Suite(.timeLimit(.minutes(1))) struct SecureTransportCommitmentTests {
    /// A hand-driven Noise peer over `base`, writing whatever payloads a test chooses.
    private struct RawPeer {
        var noise: HandshakeState
        var iterator: AsyncThrowingStream<Frame, any Error>.Iterator
        let base: MemoryTransport

        init(base: MemoryTransport, role: HandshakeState.Role) {
            self.base = base
            noise = HandshakeState(role: role, staticKey: Curve25519.KeyAgreement.PrivateKey())
            iterator = base.frames.makeAsyncIterator()
        }

        mutating func write(_ payload: Data) async throws {
            try await base.send(Frame(kind: .data, payload: try noise.writeMessage(payload: payload)))
        }

        mutating func read() async throws -> Data {
            guard let frame = try await iterator.next() else { throw SecureTransportError.handshakeIncomplete }
            return try noise.readMessage(frame.payload)
        }
    }

    private static let nonce = Data(repeating: 7, count: 32)

    @Test func aMatchingNonceCompletesWithMatchingHashes() async throws {
        let (rawBase, serverBase) = MemoryTransport.pair()
        let server = SecureTransport(base: serverBase, role: .responder, staticKey: Curve25519.KeyAgreement.PrivateKey())
        defer { server.cancel(); rawBase.cancel() }
        async let result = startResult(server)
        var raw = RawPeer(base: rawBase, role: .initiator)
        try await raw.write(SecureTransport.commitment(to: Self.nonce))
        #expect(try await raw.read().isEmpty)
        try await raw.write(Self.nonce)
        #expect(try await result == nil)
        #expect(server.handshakeHash == raw.noise.handshakeHash)
    }

    @Test func aNonceThatDoesNotMatchTheCommitmentFailsTheResponder() async throws {
        let (rawBase, serverBase) = MemoryTransport.pair()
        let server = SecureTransport(base: serverBase, role: .responder, staticKey: Curve25519.KeyAgreement.PrivateKey())
        defer { server.cancel(); rawBase.cancel() }
        async let result = startResult(server)
        var raw = RawPeer(base: rawBase, role: .initiator)
        try await raw.write(SecureTransport.commitment(to: Self.nonce))
        _ = try await raw.read()
        try await raw.write(Data(repeating: 8, count: 32))
        #expect(try await result == .malformedHandshake)
        #expect(serverBase.isCancelled)
        #expect(server.handshakeHash == nil)
    }

    @Test(arguments: [0, 31, 33])
    func aCommitmentOfTheWrongLengthFailsTheResponder(length: Int) async throws {
        let (rawBase, serverBase) = MemoryTransport.pair()
        let server = SecureTransport(base: serverBase, role: .responder, staticKey: Curve25519.KeyAgreement.PrivateKey())
        defer { server.cancel(); rawBase.cancel() }
        async let result = startResult(server)
        var raw = RawPeer(base: rawBase, role: .initiator)
        try await raw.write(Data(repeating: 1, count: length))
        #expect(try await result == .malformedHandshake)
        #expect(serverBase.sent.isEmpty)
    }

    @Test(arguments: [0, 31, 33])
    func aNonceOfTheWrongLengthFailsTheResponder(length: Int) async throws {
        let (rawBase, serverBase) = MemoryTransport.pair()
        let server = SecureTransport(base: serverBase, role: .responder, staticKey: Curve25519.KeyAgreement.PrivateKey())
        defer { server.cancel(); rawBase.cancel() }
        async let result = startResult(server)
        var raw = RawPeer(base: rawBase, role: .initiator)
        let nonce = Data(repeating: 7, count: length)
        try await raw.write(SecureTransport.commitment(to: nonce))
        _ = try await raw.read()
        try await raw.write(nonce)
        #expect(try await result == .malformedHandshake)
    }

    @Test func aPayloadInMessageTwoFailsTheInitiator() async throws {
        let (clientBase, rawBase) = MemoryTransport.pair()
        let client = SecureTransport(base: clientBase, role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
        defer { client.cancel(); rawBase.cancel() }
        async let result = startResult(client)
        var raw = RawPeer(base: rawBase, role: .responder)
        #expect(try await raw.read().count == 32)
        try await raw.write(Data([1]))
        #expect(try await result == .malformedHandshake)
        #expect(clientBase.sent.count == 1)
    }

    @Test func theInitiatorRevealsTheNonceItCommittedTo() async throws {
        let (clientBase, rawBase) = MemoryTransport.pair()
        let client = SecureTransport(base: clientBase, role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
        defer { client.cancel(); rawBase.cancel() }
        async let result = startResult(client)
        var raw = RawPeer(base: rawBase, role: .responder)
        let commitment = try await raw.read()
        try await raw.write(Data())
        let nonce = try await raw.read()
        #expect(nonce.count == 32)
        #expect(SecureTransport.commitment(to: nonce) == commitment)
        #expect(try await result == nil)
        #expect(client.handshakeHash == raw.noise.handshakeHash)
    }

    @Test func handshakesBetweenTheSameKeysGetFreshHashes() async throws {
        let clientKey = Curve25519.KeyAgreement.PrivateKey()
        let serverKey = Curve25519.KeyAgreement.PrivateKey()
        var hashes: Set<Data> = []
        for _ in 0..<2 {
            let (clientBase, serverBase) = MemoryTransport.pair()
            let client = SecureTransport(base: clientBase, role: .initiator, staticKey: clientKey)
            let server = SecureTransport(base: serverBase, role: .responder, staticKey: serverKey)
            defer { client.cancel(); server.cancel() }
            try await within {
                async let a: Void = client.start()
                async let b: Void = server.start()
                _ = try await (a, b)
            }
            hashes.insert(try #require(client.handshakeHash))
            #expect(server.handshakeHash == client.handshakeHash)
        }
        #expect(hashes.count == 2)
    }

    /// What stops a man in the middle grinding the code: with every key fixed, the final hash still depends on
    /// the nonce, which the initiator committed to before it saw the responder's ephemeral and reveals only after.
    @Test func theFinalHashDependsOnTheRevealedNonce() throws {
        let initiatorStatic = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 1, count: 32))
        let responderStatic = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 2, count: 32))
        let initiatorEphemeral = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 3, count: 32))
        let responderEphemeral = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 4, count: 32))
        func responderHash(nonce: Data) throws -> Data {
            var initiator = HandshakeState(role: .initiator, staticKey: initiatorStatic, ephemeral: initiatorEphemeral, prologue: Data())
            var responder = HandshakeState(role: .responder, staticKey: responderStatic, ephemeral: responderEphemeral, prologue: Data())
            _ = try responder.readMessage(try initiator.writeMessage(payload: SecureTransport.commitment(to: nonce)))
            _ = try initiator.readMessage(try responder.writeMessage())
            #expect(try responder.readMessage(try initiator.writeMessage(payload: nonce)) == nonce)
            #expect(responder.handshakeHash == initiator.handshakeHash)
            return responder.handshakeHash
        }
        let a = Data(repeating: 0xA, count: 32)
        let b = Data(repeating: 0xB, count: 32)
        #expect(try responderHash(nonce: a) == responderHash(nonce: a))
        #expect(try responderHash(nonce: a) != responderHash(nonce: b))
    }
}

/// Noise over a real loopback `WebSocketListener`: the accepted side caps cleartext messages until the
/// handshake completes, then carries full-size frames.
@Suite(.timeLimit(.minutes(1))) struct SecureTransportOverWebSocketTests {
    private struct Rig {
        let listener: WebSocketListener
        let client: SecureTransport
        let server: SecureTransport

        func cancel() { client.cancel(); server.cancel(); listener.stop() }
    }

    private func rig() async throws -> Rig {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        async let dialed = WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        var accepted = listener.accepted.makeAsyncIterator()
        let base = try #require(await accepted.next())
        let server = SecureTransport(base: base, role: .responder, staticKey: Curve25519.KeyAgreement.PrivateKey())
        let client = SecureTransport(base: try await dialed, role: .initiator, staticKey: Curve25519.KeyAgreement.PrivateKey())
        return Rig(listener: listener, client: client, server: server)
    }

    @Test func oneMiBFramesPassBothWaysAfterTheHandshake() async throws {
        let rig = try await rig()
        defer { rig.cancel() }
        async let serverStarted: Void = rig.server.start()
        try await rig.client.start()
        try await serverStarted
        // Sent the moment the initiator's start() returns: it may reach the responder before its reader has
        // processed the last handshake message.
        let big = Frame(kind: .data, payload: Data(repeating: 0x5A, count: 1 << 20))
        try await rig.client.send(big)
        try await rig.client.send(Frame(kind: .control, payload: Data("after".utf8)))
        #expect(try await receive(rig.server, count: 2) == [big, Frame(kind: .control, payload: Data("after".utf8))])
        try await rig.server.send(big)
        #expect(try await receive(rig.client, count: 1) == [big])
    }

    @Test func anOversizedFirstMessageFailsTheResponder() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        defer { listener.stop() }
        async let dialed = WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        var accepted = listener.accepted.makeAsyncIterator()
        let server = SecureTransport(base: try #require(await accepted.next()), role: .responder, staticKey: Curve25519.KeyAgreement.PrivateKey())
        let raw = try await dialed
        defer { raw.cancel(); server.cancel() }
        async let started = startError(server)
        try await raw.send(Frame(kind: .data, payload: Data(count: 64 * 1024)))
        guard case .handshakeMessageTooLarge? = try await started as? WebSocketTransportError else {
            Issue.record("expected the base's handshakeMessageTooLarge"); return
        }
        #expect(await finishes { _ = await finalError(of: raw) })
    }
}
