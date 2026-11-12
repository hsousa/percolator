import Foundation
import PercolatorProtocol

/// Caps for remote connections (ADR 0007): handshakes per minute per source (IPv6 by /64, `PeerAddress.rateKey`),
/// sources tracked at once, connections still in the handshake, connections adopted into the daemon, and a global cap
/// on completed unknown-key handshakes (each one a 2^-20 guess at a pairing code) with a cooldown once it trips.
actor ConnectionLimiter {
    struct Ticket: Hashable, Sendable {
        let id: UInt64
        /// The peer's raw address (not its rate key).
        let source: String
    }

    private static let window: Duration = .seconds(60)

    private let maxPreAuth: Int
    private let maxAdopted: Int
    private let handshakesPerMinute: Int
    private let unknownKeysPerMinute: Int
    private let unknownKeyCooldown: Duration
    private let maxTrackedSources: Int
    /// Time elapsed since the limiter was created, read from whichever clock it was given.
    private let elapsed: @Sendable () -> Duration
    private var nextID: UInt64 = 0
    private var preAuth = Set<Ticket>()
    private var adopted = Set<Ticket>()
    /// Admissions in time order (offsets of `elapsed`) with their rate key; entries before `logHead` have expired.
    /// At most `maxTrackedSources * handshakesPerMinute` live entries.
    private var log: [(at: Duration, key: String)] = []
    private var logHead = 0
    /// Live admissions per rate key; a key leaves when its last one expires.
    private var counts: [String: Int] = [:]
    /// Unknown-key handshakes allowed in the window (at most `unknownKeysPerMinute`).
    private var unknownKeys: [Duration] = []
    private var unknownKeysRefusedUntil: Duration?

    init(
        maxPreAuth: Int = 16, maxAdopted: Int = 32, handshakesPerMinute: Int = 10, unknownKeysPerMinute: Int = 30,
        unknownKeyCooldown: Duration = .seconds(300), maxTrackedSources: Int = 4096
    ) {
        self.init(
            maxPreAuth: maxPreAuth, maxAdopted: maxAdopted, handshakesPerMinute: handshakesPerMinute,
            unknownKeysPerMinute: unknownKeysPerMinute, unknownKeyCooldown: unknownKeyCooldown,
            maxTrackedSources: maxTrackedSources, clock: ContinuousClock()
        )
    }

    init<C: Clock>(
        maxPreAuth: Int = 16, maxAdopted: Int = 32, handshakesPerMinute: Int = 10, unknownKeysPerMinute: Int = 30,
        unknownKeyCooldown: Duration = .seconds(300), maxTrackedSources: Int = 4096, clock: C
    ) where C.Duration == Duration {
        self.maxPreAuth = maxPreAuth
        self.maxAdopted = maxAdopted
        self.handshakesPerMinute = handshakesPerMinute
        self.unknownKeysPerMinute = unknownKeysPerMinute
        self.unknownKeyCooldown = unknownKeyCooldown
        self.maxTrackedSources = maxTrackedSources
        let origin = clock.now
        elapsed = { origin.duration(to: clock.now) }
    }

    /// A ticket for a new connection from `source`, or nil when its rate key is over its rate, the tracked-source map is
    /// full and the key is new, or the pre-auth cap is full. A refusal is not recorded.
    func admit(source: String) -> Ticket? {
        let now = elapsed()
        expire(now: now)
        let key = PeerAddress.rateKey(source)
        let recent = counts[key] ?? 0
        guard recent < handshakesPerMinute, recent > 0 || counts.count < maxTrackedSources, preAuth.count < maxPreAuth else {
            return nil
        }
        counts[key] = recent + 1
        log.append((now, key))
        nextID += 1
        let ticket = Ticket(id: nextID, source: source)
        preAuth.insert(ticket)
        return ticket
    }

    /// Whether a completed handshake with an unknown key (no paired device, no invitation) may go on to pairing. Past
    /// `unknownKeysPerMinute` in the window, every unknown key is refused for `unknownKeyCooldown`; refusals don't
    /// count and don't extend it.
    func admitUnknownKey() -> Bool {
        let now = elapsed()
        if let until = unknownKeysRefusedUntil {
            guard now >= until else { return false }
            unknownKeysRefusedUntil = nil
        }
        unknownKeys.removeAll { now - $0 >= Self.window }
        guard unknownKeys.count < unknownKeysPerMinute else {
            unknownKeysRefusedUntil = now + unknownKeyCooldown
            unknownKeys = []
            return false
        }
        unknownKeys.append(now)
        return true
    }

    /// Moves a handshaken connection from pre-auth to adopted. False when the adopted cap is reached (the ticket stays
    /// pre-auth; the caller releases it) or the ticket isn't pre-auth.
    func authenticated(_ ticket: Ticket) -> Bool {
        guard preAuth.contains(ticket), adopted.count < maxAdopted else { return false }
        preAuth.remove(ticket)
        adopted.insert(ticket)
        return true
    }

    func release(_ ticket: Ticket) {
        preAuth.remove(ticket)
        adopted.remove(ticket)
        // Rate history is kept: closing a connection doesn't refund its handshake.
    }

    /// Drops admissions that left the window (amortized O(1) per admission), compacting the log once half is expired.
    private func expire(now: Duration) {
        while logHead < log.count, now - log[logHead].at >= Self.window {
            let key = log[logHead].key
            let left = (counts[key] ?? 1) - 1
            counts[key] = left > 0 ? left : nil
            logHead += 1
        }
        if logHead > 0, logHead * 2 >= log.count {
            log.removeFirst(logHead)
            logHead = 0
        }
    }

    var preAuthCount: Int { preAuth.count }
    var adoptedCount: Int { adopted.count }
    /// Rate keys with rate history still held (tests).
    var trackedSourceCount: Int { counts.count }
    /// Log entries held in storage, expired ones included (tests).
    var loggedAdmissionStorage: Int { log.count }
}
