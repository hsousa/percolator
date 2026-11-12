import Foundation
import PercolatorProtocol
import Synchronization

/// Binds person tickets to local socket connections (ADR 0005, #515, ADR 0007). `PersonConnections` opens a nonce for
/// each local connection (sent before hello), redeems a hello's ticket for that connection, and closes the connection
/// after its hello and when it ends.
protocol PersonVerifier: Sendable {
    /// A fresh nonce for `connection`, whose accept-time peer is `peer` (nil: never the person).
    func open(connection: UUID, peer: PersonPeer?) async -> String
    /// True only for a ticket this daemon issued for `connection`, unused and unexpired. Any answer spends it.
    func redeem(_ ticket: String, connection: UUID) async -> Bool
    /// Voids `connection`'s nonce and unredeemed tickets.
    func close(connection: UUID) async
}

/// The nonces and tickets of the XPC rendezvous (`PersonRendezvous`). A nonce names one open local connection and its
/// accept-time peer; the rendezvous trades it, once, for a ticket only when the XPC message's sender (audit token pid +
/// pidversion) is that peer. A ticket (32 random bytes, `lifetime` 30 s) redeems once, only on that connection. In memory
/// only, so a daemon restart voids everything. Synchronous (a lock, not an actor) because the XPC message handler must
/// answer synchronously.
final class PersonTickets<C: Clock>: PersonVerifier where C.Duration == Duration, C: Sendable, C.Instant: Sendable {
    static var lifetime: Duration { .seconds(30) }
    /// Outstanding tickets at most; issuing past it drops the oldest (only a verified peer can issue, so this only
    /// bounds a misbehaving app). Nonces need no cap: one per live local connection, closed at its hello or end.
    static var capacity: Int { 64 }

    private struct Ticket {
        var bytes: [UInt8]
        var connection: UUID
        var expires: C.Instant
    }

    private struct State {
        /// Open nonces: connection and its accept-time peer.
        var nonces: [String: (connection: UUID, peer: PersonPeer?)] = [:]
        /// Each connection's open nonce (reverse of `nonces`), so `close` is by key.
        var nonceOf: [UUID: String] = [:]
        /// Issue order, oldest first.
        var tickets: [Ticket] = []
    }

    private let clock: C
    private let state = Mutex(State())

    init(clock: C) {
        self.clock = clock
    }

    private static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    func open(connection: UUID, peer: PersonPeer?) -> String {
        let nonce = Self.random()
        state.withLock { state in
            // One nonce per connection: a second open replaces the first.
            if let old = state.nonceOf.updateValue(nonce, forKey: connection) { state.nonces[old] = nil }
            state.nonces[nonce] = (connection, peer)
        }
        return nonce
    }

    /// The rendezvous's answer to `sender` asking with `nonce`: a ticket for the nonce's connection, or nil (unknown or
    /// spent nonce, unknown peer, or a sender that isn't the peer). The nonce is spent either way.
    func issue(nonce: String, from sender: PersonPeer) -> String? {
        guard PersonTicket.isValid(nonce) else { return nil }
        let now = clock.now
        return state.withLock { state in
            guard let entry = state.nonces.removeValue(forKey: nonce) else { return nil }
            state.nonceOf[entry.connection] = nil
            guard let peer = entry.peer, peer == sender else { return nil }
            let ticket = Self.random()
            state.tickets.removeAll { $0.expires <= now }
            state.tickets.append(Ticket(bytes: Array(ticket.utf8), connection: entry.connection, expires: now.advanced(by: Self.lifetime)))
            if state.tickets.count > Self.capacity { state.tickets.removeFirst(state.tickets.count - Self.capacity) }
            return ticket
        }
    }

    func redeem(_ ticket: String, connection: UUID) -> Bool {
        guard PersonTicket.isValid(ticket) else { return false }
        let offered = Array(ticket.utf8)
        let now = clock.now
        return state.withLock { state in
            state.tickets.removeAll { $0.expires <= now }
            guard let index = state.tickets.firstIndex(where: { ToolTokenRegistry.constantTimeEquals($0.bytes, offered) }) else { return false }
            return state.tickets.remove(at: index).connection == connection
        }
    }

    func close(connection: UUID) {
        state.withLock { state in
            if let nonce = state.nonceOf.removeValue(forKey: connection) { state.nonces[nonce] = nil }
            // Bounded by `capacity`.
            state.tickets.removeAll { $0.connection == connection }
        }
    }

    /// Outstanding unexpired tickets, for tests.
    var outstanding: Int {
        let now = clock.now
        return state.withLock { $0.tickets.count { $0.expires > now } }
    }

    /// Open nonces, for tests.
    var openNonces: Int { state.withLock { $0.nonces.count } }
}
