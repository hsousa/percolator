import Foundation

/// Caps for remote connections: handshakes per minute per peer address, connections still in the handshake, and
/// connections adopted into the daemon.
actor ConnectionLimiter {
    struct Ticket: Hashable, Sendable {
        let id: UInt64
        let source: String
    }

    private static let window: Duration = .seconds(60)

    private let maxPreAuth: Int
    private let maxAdopted: Int
    private let handshakesPerMinute: Int
    /// Time elapsed since the limiter was created, read from whichever clock it was given.
    private let elapsed: @Sendable () -> Duration
    private var nextID: UInt64 = 0
    private var preAuth = Set<Ticket>()
    private var adopted = Set<Ticket>()
    /// Admission times per source, as offsets of `elapsed`.
    private var attempts: [String: [Duration]] = [:]

    init(maxPreAuth: Int = 16, maxAdopted: Int = 32, handshakesPerMinute: Int = 10) {
        self.init(maxPreAuth: maxPreAuth, maxAdopted: maxAdopted, handshakesPerMinute: handshakesPerMinute, clock: ContinuousClock())
    }

    init<C: Clock>(maxPreAuth: Int = 16, maxAdopted: Int = 32, handshakesPerMinute: Int = 10, clock: C) where C.Duration == Duration {
        self.maxPreAuth = maxPreAuth
        self.maxAdopted = maxAdopted
        self.handshakesPerMinute = handshakesPerMinute
        let origin = clock.now
        elapsed = { origin.duration(to: clock.now) }
    }

    /// A ticket for a new connection from `source`, or nil when that source is over its rate or the pre-auth cap is full.
    func admit(source: String) -> Ticket? {
        let now = elapsed()
        // Drop sources whose every attempt has left the window, so one-off peers don't accumulate.
        attempts = attempts.filter { _, times in times.contains { now - $0 < Self.window } }
        var recent = (attempts[source] ?? []).filter { now - $0 < Self.window }
        guard recent.count < handshakesPerMinute, preAuth.count < maxPreAuth else {
            attempts[source] = recent.isEmpty ? nil : recent
            return nil
        }
        recent.append(now)
        attempts[source] = recent
        nextID += 1
        let ticket = Ticket(id: nextID, source: source)
        preAuth.insert(ticket)
        return ticket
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

    var preAuthCount: Int { preAuth.count }
    var adoptedCount: Int { adopted.count }
    /// Sources with rate history still held (tests).
    var trackedSourceCount: Int { attempts.count }
}
