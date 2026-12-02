import CryptoKit
import Foundation
import Synchronization

public enum SecureTransportError: Error, Equatable, Sendable {
    /// `send` before the handshake completed (nothing is ever sent in cleartext).
    case notEstablished
    /// The base transport did not start, or the handshake did not finish, within `handshakeTimeout`.
    case handshakeTimeout
    /// A handshake message is over `SecureTransport.maxHandshakeMessageLength` bytes.
    case handshakeMessageTooLarge(Int)
    /// A handshake message is too short, has a bad key, or carries the wrong payload (a commitment or nonce of the
    /// wrong length, a payload in message 2, or a nonce that doesn't match its commitment).
    case malformedHandshake
    /// A `.control` frame on the wire (every Noise message travels as `.data`; the one exception is an invitation
    /// refusal the initiator reads in place of message 2, `invitationRefused`).
    case unexpectedFrameKind(FrameKind)
    /// A message failed authentication: tampered, replayed, reordered or truncated.
    case decryptionFailed
    /// The base stream ended before the handshake completed.
    case handshakeIncomplete
    /// A direction's nonce reached 2^64-1.
    case nonceExhausted
    /// `cancel()` was called. `frames` finishes cleanly, never throwing it.
    case cancelled
    /// The base stream ended cleanly after the handshake: `frames` finishes without throwing (it is never
    /// thrown through `frames`). `send` and `start` throw it afterwards, telling a peer close from `cancelled`.
    case closed
    /// An invited handshake was refused: the responder's lookup answered `reason` (the responder fails with it after
    /// sending the cleartext refusal frame; the initiator with it on reading that frame). Unauthenticated.
    case invitationRefused(InvitationRefusal)
}

/// A `FrameTransport` decorator that runs `Noise_XX_25519_ChaChaPoly_SHA256` over `base`, then carries
/// every frame encrypted: `FrameCodec.encodeBody`, sealed, sent as one `.data` frame (so the kind is hidden too).
/// Each handshake message is one `.data` frame. The initiator commits to a fresh 32-byte nonce `n`: message 1 carries
/// `SHA256(n)`, message 3 carries `n` (the responder checks it), message 2 is empty. Both are mixed into
/// `handshakeHash`, so a man in the middle can't grind its ephemeral keys until the hashes it shares with each end
/// agree on a pairing code (#162). An initiator holding an invitation runs `Noise_XXpsk0` keyed by its token instead
/// (`InvitedHandshake`): its message 1 is prefixed by the invitation's clear 16-byte id (96 bytes against plain
/// XX's 64), the responder asks its `invitationLookup` for that id's PSK, and on a refusal answers one cleartext
/// `.control` frame (the `InvitationRefusal` byte) and fails. Any failure cancels `base` and finishes
/// `frames`: a channel failure (timeout, bad handshake, decrypt failure, nonce exhaustion) with a
/// `SecureTransportError`; a failure of `base` itself, a `FrameError` from a decrypted body, and
/// `FramedConnectionError.receiveBufferOverflow` pass through unchanged; `cancel()` and a clean end of `base`
/// after the handshake (`cancelled`, `closed`) finish it without an error.
/// The caller authorizes the peer from `peerStaticKey` after `start()`.
public final class SecureTransport: FrameTransport, @unchecked Sendable {
    public enum Role: Sendable {
        case initiator, responder
    }

    /// Largest accepted handshake message (ours are 64 or 96 (invited), 96 and 96 bytes).
    public static let maxHandshakeMessageLength = 1024
    /// Length of the initiator's nonce, and of its commitment `SHA256(nonce)`.
    static let nonceLength = 32
    /// Largest frame payload: tag byte + payload + 16-byte tag must fit one `.data` frame of `base`.
    /// This departs from Noise's 65535-byte message limit (about 16 MiB per message instead): both ends are
    /// Percolator and ChaChaPoly has no practical limit at this size, but it won't interoperate with stock Noise
    /// libraries.
    public static let maxPayloadLength = FrameCodec.maxFrameLength - 1 - 1 - CipherState.tagLength
    public var maxPayloadLength: Int { Self.maxPayloadLength }
    /// Largest payload a not-yet-admitted peer may send over an accepted WebSocket (a hello is tiny): the base caps its
    /// messages to one sealed frame of it until `admit()` (#525).
    public static let maxUnadmittedPayloadLength = 64 * 1024

    private enum Phase {
        case idle
        case handshaking
        case ready
        case failed(any Error)
    }

    /// One `start()` call: registered before its continuation exists, so a cancellation can arrive first.
    private enum StartWait {
        case pending
        case cancelled
        case waiting(CheckedContinuation<Void, any Error>)
    }

    private struct State {
        var phase = Phase.idle
        var starts: [Int: StartWait] = [:]
        var nextStartID = 0
        var receiveNonceForTesting: UInt64?
        var sender: CipherState?
        var peerStaticKey: Curve25519.KeyAgreement.PublicKey?
        var handshakeHash: Data?
        var invitationID: Data?
        var reader: Task<Void, Never>?
        var timer: Task<Void, Never>?
        /// FIFO send lock, so nonce order is wire order.
        var sending = false
        var sendWaiters: [CheckedContinuation<Void, Never>] = []
        /// Over a capping base, until `admit()`: unread decrypted frames are capped at
        /// `WebSocketTransport.maxUnadmittedBufferedBytes` (#525).
        var capped = false
        var unread = UnreadBytes()
    }

    private let base: any FrameTransport
    private let role: Role
    private let staticKey: Curve25519.KeyAgreement.PrivateKey
    private let invitation: InvitedHandshake.Token?
    private let invitationLookup: (@Sendable (Data) async -> InvitationPSKLookup)?
    private let handshakeTimeout: Duration
    private let state = Mutex(State())
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    private let frameCapacity: Int
    public let frames: AsyncThrowingStream<Frame, any Error>

    /// `invitation` (initiator only) runs the invited handshake keyed by that token. `invitationLookup` (responder
    /// only) answers an invited message 1's id; it is called once per invited handshake, after message 1 arrived,
    /// never for a plain one, and must not consume the invitation. Without it the responder takes plain XX only.
    public init(
        base: any FrameTransport,
        role: Role,
        staticKey: Curve25519.KeyAgreement.PrivateKey,
        invitation: InvitedHandshake.Token? = nil,
        invitationLookup: (@Sendable (Data) async -> InvitationPSKLookup)? = nil,
        handshakeTimeout: Duration = .seconds(10),
        frameCapacity: Int = FramedConnection.defaultFrameCapacity
    ) {
        precondition(frameCapacity > 0, "frameCapacity must be positive")
        precondition(invitation == nil || role == .initiator, "only an initiator holds an invitation")
        precondition(invitationLookup == nil || role == .responder, "only a responder looks invitations up")
        self.base = base
        self.role = role
        self.staticKey = staticKey
        self.invitation = invitation
        self.invitationLookup = invitationLookup
        self.handshakeTimeout = handshakeTimeout
        self.frameCapacity = frameCapacity
        let capped = (base as? any HandshakeGatedTransport)?.capsUntilAdmitted ?? false
        state.withLock { $0.capped = capped }
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingOldest(frameCapacity))
        frames = stream
        self.continuation = continuation
        // The consumer stopped iterating (or the transport finished): release the base. Never captures `self`.
        continuation.onTermination = { _ in base.cancel() }
    }

    /// The peer's authenticated static key, once `start()` has returned.
    public var peerStaticKey: Curve25519.KeyAgreement.PublicKey? { state.withLock { $0.peerStaticKey } }

    /// The final Noise handshake hash (same on both ends), once `start()` has returned.
    public var handshakeHash: Data? { state.withLock { $0.handshakeHash } }

    /// The 16-byte invitation id the handshake authenticated, once an invited (PSK) handshake completed; nil for a
    /// plain one. On the responder it is the only proof that the peer holds that invitation's token.
    public var invitationID: Data? { state.withLock { $0.invitationID } }

    /// Starts `base` and runs the handshake. Safe to call again or concurrently: later calls wait for the same outcome.
    /// A cancelled caller stops waiting with `CancellationError`; the handshake goes on for everyone else.
    public func start() async throws {
        let id = state.withLock { state -> Int in
            state.nextStartID += 1
            state.starts[state.nextStartID] = .pending
            return state.nextStartID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                enum Action { case resume, fail(any Error), wait }
                let action = state.withLock { state -> Action in
                    if case .cancelled? = state.starts.removeValue(forKey: id) { return .fail(CancellationError()) }
                    switch state.phase {
                    case .ready: return .resume
                    case .failed(let error): return .fail(error)
                    case .handshaking:
                        state.starts[id] = .waiting(done)
                        return .wait
                    case .idle:
                        state.phase = .handshaking
                        state.starts[id] = .waiting(done)
                        // Created under the lock so a concurrent `fail` always sees (and cancels) them.
                        state.reader = Task { await self.run() }
                        state.timer = Task { [weak self, handshakeTimeout] in
                            try? await Task.sleep(for: handshakeTimeout)
                            guard !Task.isCancelled else { return }
                            self?.handshakeTimerFired()
                        }
                        return .wait
                    }
                }
                switch action {
                case .resume: done.resume()
                case .fail(let error): done.resume(throwing: error)
                case .wait: break
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                switch state.starts[id] {
                case .pending?:
                    state.starts[id] = .cancelled
                    return nil
                case .waiting(let waiter)?:
                    state.starts[id] = nil
                    return waiter
                case .cancelled?, nil:
                    return nil
                }
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    /// Throws `notEstablished` before the handshake completes, `FrameError.frameTooLarge` over `maxPayloadLength`,
    /// or the channel's failure.
    public func send(_ frame: Frame) async throws {
        try checkReady()
        guard frame.payload.count <= Self.maxPayloadLength else {
            // The would-be wire length: tag byte + inner tag byte + payload + AEAD tag.
            throw FrameError.frameTooLarge(1 + 1 + frame.payload.count + CipherState.tagLength)
        }
        let body = try FrameCodec.encodeBody(frame)
        await acquireSendLock()
        defer { releaseSendLock() }
        let sealed: Data
        do {
            sealed = try state.withLock { state -> Data in
                if case .failed(let error) = state.phase { throw error }
                guard var sender = state.sender else { throw SecureTransportError.notEstablished }
                defer { state.sender = sender }
                return try sender.encrypt(ad: Data(), plaintext: body)
            }
        } catch NoiseError.nonceExhausted {
            fail(SecureTransportError.nonceExhausted)
            throw SecureTransportError.nonceExhausted
        }
        do {
            try await base.send(Frame(kind: .data, payload: sealed))
        } catch {
            // The nonce is spent whether or not anything was written: the next frame would fail on the peer
            // as `decryptionFailed`, so end the channel now instead.
            fail(error)
            throw error
        }
    }

    public func cancel() {
        fail(SecureTransportError.cancelled)
    }

    /// The base transport's answer: pings are WebSocket control frames below the encryption (#842).
    public func checkAlive() async -> Bool {
        await base.checkAlive()
    }

    public func tolerateSilence(_ tolerated: Bool) {
        base.tolerateSilence(tolerated)
    }

    /// The device on top was admitted (#525): lifts the unread-byte cap here and the base's message and unread caps.
    /// A no-op over a base that never caps (a dialled or local connection).
    public func admit() {
        state.withLock { state in
            state.capped = false
            state.unread = UnreadBytes()
        }
        (base as? any HandshakeGatedTransport)?.admit()
    }

    // MARK: - Internals

    private func checkReady() throws {
        try state.withLock { state in
            switch state.phase {
            case .ready: return
            case .failed(let error): throw error
            case .idle, .handshaking: throw SecureTransportError.notEstablished
            }
        }
    }

    private func run() async {
        do {
            // XX: the responder reads messages 1 and 3, the initiator message 2.
            (base as? any HandshakeGatedTransport)?.beginHandshake(receiving: role == .responder ? 2 : 1)
            try await base.start()
            var iterator = base.frames.makeAsyncIterator()
            var receiver = try await handshake(&iterator)
            if let nonce = state.withLock({ $0.receiveNonceForTesting }) { receiver.setNonce(nonce) }
            while let frame = try await iterator.next() {
                guard frame.kind == .data else { throw SecureTransportError.unexpectedFrameKind(frame.kind) }
                let body = try receiver.decrypt(ad: Data(), ciphertext: frame.payload)
                let decoded = try FrameCodec.decodeBody(body)
                let result = continuation.yield(decoded)
                if case .dropped = result { throw FramedConnectionError.receiveBufferOverflow }
                let overBudget = state.withLock { state -> Bool in
                    guard state.capped else { return false }
                    let unread = state.unread.yielded(decoded.payload.count, result: result, capacity: frameCapacity)
                    return unread > WebSocketTransport.maxUnadmittedBufferedBytes
                }
                if overBudget { throw FramedConnectionError.receiveBufferOverflow }
            }
            finish(error: nil)
        } catch {
            finish(error: error)
        }
    }

    /// The initiator's commitment to `nonce`, sent in message 1.
    static func commitment(to nonce: Data) -> Data {
        Data(SHA256.hash(data: nonce))
    }

    /// Reads the peer's next handshake frame: a `.data` frame within `maxHandshakeMessageLength`. With
    /// `refusalAllowed` (the initiator waiting for message 2), a `.control` frame whose payload is one valid
    /// `InvitationRefusal` byte is the responder's refusal; any other `.control` frame is `unexpectedFrameKind`.
    private static func readHandshakeFrame(
        _ iterator: inout AsyncThrowingStream<Frame, any Error>.Iterator, refusalAllowed: Bool = false
    ) async throws -> Data {
        guard let frame = try await iterator.next() else { throw SecureTransportError.handshakeIncomplete }
        guard frame.kind == .data else {
            if refusalAllowed, frame.payload.count == 1, let reason = InvitationRefusal(rawValue: frame.payload[frame.payload.startIndex]) {
                throw SecureTransportError.invitationRefused(reason)
            }
            throw SecureTransportError.unexpectedFrameKind(frame.kind)
        }
        guard frame.payload.count <= maxHandshakeMessageLength else {
            throw SecureTransportError.handshakeMessageTooLarge(frame.payload.count)
        }
        return frame.payload
    }

    /// Reads the peer's next handshake message and returns its decrypted payload.
    private static func readHandshakeMessage(
        _ iterator: inout AsyncThrowingStream<Frame, any Error>.Iterator, _ noise: inout HandshakeState, refusalAllowed: Bool = false
    ) async throws -> Data {
        try noise.readMessage(try await readHandshakeFrame(&iterator, refusalAllowed: refusalAllowed))
    }

    /// The responder's side of message 1, plain or invited (told apart by length): returns the Noise state that
    /// read it, the commitment it carried and, for an invited one, the id. A refused id sends the cleartext
    /// refusal frame and throws `invitationRefused`. Also throws `malformedHandshake` (an unexpected length, an
    /// invited message 1 with no lookup, or a PSK that isn't 32 bytes) and whatever the frame read or the Noise
    /// state throws (`decryptionFailed` for a wrong token, a bad key, ...).
    private func readMessageOne(
        _ iterator: inout AsyncThrowingStream<Frame, any Error>.Iterator
    ) async throws -> (noise: HandshakeState, commitment: Data, invitationID: Data?) {
        let message = try await Self.readHandshakeFrame(&iterator)
        switch message.count {
        case InvitedHandshake.plainMessageOneLength:
            var noise = HandshakeState(role: .responder, staticKey: staticKey)
            let commitment = try noise.readMessage(message)
            return (noise, commitment, nil)
        case InvitedHandshake.invitedMessageOneLength:
            guard let invitationLookup else { throw SecureTransportError.malformedHandshake }
            let id = Data(message.prefix(InvitedHandshake.idLength))
            switch await invitationLookup(id) {
            case .refused(let reason):
                // Unauthenticated and in clear (there is no key yet): the initiator only learns not to retry here.
                try? await base.send(Frame(kind: .control, payload: Data([reason.rawValue])))
                throw SecureTransportError.invitationRefused(reason)
            case .psk(let psk):
                guard psk.count == HandshakeState.pskLength else { throw SecureTransportError.malformedHandshake }
                var noise = HandshakeState(role: .responder, staticKey: staticKey, psk: psk)
                let commitment = try noise.readMessage(Data(message.dropFirst(InvitedHandshake.idLength)))
                return (noise, commitment, id)
            }
        default:
            throw SecureTransportError.malformedHandshake
        }
    }

    /// Runs XX (or XXpsk0 for an invitation) over `iterator`/`base.send`; on success publishes the send cipher and
    /// peer identity and returns the receive cipher (only this reader touches it).
    private func handshake(_ iterator: inout AsyncThrowingStream<Frame, any Error>.Iterator) async throws -> CipherState {
        var noise: HandshakeState
        var invitationID: Data?
        switch role {
        case .initiator:
            noise = HandshakeState(role: .initiator, staticKey: staticKey, psk: invitation?.psk)
            invitationID = invitation?.id
            // Committed to before the responder's ephemeral is known, revealed only after: the final hash (and
            // the pairing code cut from it) can't be ground by a man in the middle answering this initiator.
            let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            let messageOne = try noise.writeMessage(payload: Self.commitment(to: nonce))
            try await base.send(Frame(kind: .data, payload: (invitationID ?? Data()) + messageOne))
            guard try await Self.readHandshakeMessage(&iterator, &noise, refusalAllowed: invitation != nil).isEmpty else {
                throw SecureTransportError.malformedHandshake
            }
            try await base.send(Frame(kind: .data, payload: try noise.writeMessage(payload: nonce)))
        case .responder:
            let commitment: Data
            (noise, commitment, invitationID) = try await readMessageOne(&iterator)
            guard commitment.count == Self.nonceLength else { throw SecureTransportError.malformedHandshake }
            try await base.send(Frame(kind: .data, payload: try noise.writeMessage()))
            let nonce = try await Self.readHandshakeMessage(&iterator, &noise)
            // `Digest == DataProtocol` compares in constant time.
            guard nonce.count == Self.nonceLength, SHA256.hash(data: nonce) == commitment else {
                throw SecureTransportError.malformedHandshake
            }
        }
        let (sender, receiver) = noise.split()
        let established = state.withLock { state -> (waiters: [CheckedContinuation<Void, any Error>], timer: Task<Void, Never>?)? in
            guard case .handshaking = state.phase else { return nil }
            state.phase = .ready
            state.sender = sender
            state.peerStaticKey = noise.remoteStatic
            state.handshakeHash = noise.handshakeHash
            state.invitationID = invitationID
            return (Self.takeWaiters(&state), state.timer)
        }
        guard let established else { throw CancellationError() }
        established.timer?.cancel()
        (base as? any HandshakeGatedTransport)?.handshakeCompleted()
        for waiter in established.waiters { waiter.resume() }
        return receiver
    }

    /// The reader ended: a clean end after the handshake is `closed`, before it `handshakeIncomplete`;
    /// Noise errors map to `SecureTransportError`, anything else (the base's failure) passes through.
    private func finish(error: (any Error)?) {
        switch error {
        case nil:
            let isReady = state.withLock { state -> Bool in
                if case .ready = state.phase { return true }
                return false
            }
            fail(isReady ? SecureTransportError.closed : SecureTransportError.handshakeIncomplete)
        case let error as NoiseError:
            fail(Self.map(error))
        case let error?:
            fail(error)
        }
    }

    private static func map(_ error: NoiseError) -> SecureTransportError {
        switch error {
        case .decryptFailed: .decryptionFailed
        case .nonceExhausted: .nonceExhausted
        case .malformedMessage, .invalidState: .malformedHandshake
        }
    }

    /// The handshake timer's path. A timeout acts only while the handshake is still running: the timer can
    /// pass its cancellation check just as `handshake()` sets `.ready`, and must not kill the established channel.
    func handshakeTimerFired() {
        fail(SecureTransportError.handshakeTimeout, onlyWhileHandshaking: true)
    }

    /// Removes and returns the waiting `start()` continuations (pending ones see the new phase when they register).
    private static func takeWaiters(_ state: inout State) -> [CheckedContinuation<Void, any Error>] {
        var waiters: [CheckedContinuation<Void, any Error>] = []
        for (id, start) in state.starts {
            guard case .waiting(let waiter) = start else { continue }
            waiters.append(waiter)
            state.starts[id] = nil
        }
        return waiters
    }

    /// Settles the channel once: cancels `base` and both tasks, fails pending `start()`s and finishes `frames`
    /// (cleanly for `cancelled` and `closed`, else with `error`). With `onlyWhileHandshaking`, does nothing
    /// unless the phase is still `.handshaking`.
    private func fail(_ error: any Error, onlyWhileHandshaking: Bool = false) {
        let settled = state.withLock { state -> (waiters: [CheckedContinuation<Void, any Error>], tasks: [Task<Void, Never>])? in
            switch state.phase {
            case .failed: return nil
            case .handshaking: break
            case .idle, .ready: if onlyWhileHandshaking { return nil }
            }
            state.phase = .failed(error)
            state.sender = nil
            return (Self.takeWaiters(&state), [state.reader, state.timer].compactMap { $0 })
        }
        guard let settled else { return }
        for task in settled.tasks { task.cancel() }
        base.cancel()
        switch error as? SecureTransportError {
        case .cancelled?, .closed?: continuation.finish()
        default: continuation.finish(throwing: error)
        }
        for waiter in settled.waiters { waiter.resume(throwing: error) }
    }

    private func acquireSendLock() async {
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            let now = state.withLock { state -> Bool in
                if state.sending {
                    state.sendWaiters.append(turn)
                    return false
                }
                state.sending = true
                return true
            }
            if now { turn.resume() }
        }
    }

    private func releaseSendLock() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.sendWaiters.isEmpty {
                state.sending = false
                return nil
            }
            return state.sendWaiters.removeFirst()
        }
        next?.resume()
    }

    // MARK: - Testing

    /// Tests only: jump the send nonce (exhaustion).
    func setSendNonceForTesting(_ nonce: UInt64) {
        state.withLock { $0.sender?.setNonce(nonce) }
    }

    /// Tests only: the receive nonce to start transport at (exhaustion). Set before `start()`.
    func setReceiveNonceForTesting(_ nonce: UInt64) {
        state.withLock { $0.receiveNonceForTesting = nonce }
    }

    /// Tests only: waits until the reader and timeout tasks have ended.
    func waitForTasks() async {
        let tasks = state.withLock { [$0.reader, $0.timer].compactMap { $0 } }
        for task in tasks { await task.value }
    }
}
