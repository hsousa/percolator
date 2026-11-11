import Foundation
import PercolatorProtocol
import Synchronization

/// Checks a hello's `personTicket` (ADR 0005): true only for a ticket this daemon issued to a verified peer, unused and
/// unexpired. A true answer consumes it.
protocol PersonVerifier: Sendable {
    func redeem(_ ticket: String) async -> Bool
}

/// The tickets the XPC rendezvous hands to a peer that passed the code-signing check (`PersonRendezvous`): 32 random
/// bytes, single use, `lifetime` (30 s) from issue. In memory only, so a daemon restart voids every ticket. Synchronous
/// (a lock, not an actor) because the XPC message handler must answer synchronously.
final class PersonTickets<C: Clock>: PersonVerifier where C.Duration == Duration, C: Sendable, C.Instant: Sendable {
    static var lifetime: Duration { .seconds(30) }
    /// Outstanding tickets at most; issuing past it drops the oldest (only a verified peer can issue, so this only
    /// bounds a misbehaving app).
    static var capacity: Int { 64 }

    private let clock: C
    /// Issue order, oldest first.
    private let issued = Mutex<[(ticket: [UInt8], expires: C.Instant)]>([])

    init(clock: C) {
        self.clock = clock
    }

    func issue() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let ticket = bytes.map { String(format: "%02x", $0) }.joined()
        let now = clock.now
        issued.withLock { issued in
            issued.removeAll { $0.expires <= now }
            issued.append((Array(ticket.utf8), now.advanced(by: Self.lifetime)))
            if issued.count > Self.capacity { issued.removeFirst(issued.count - Self.capacity) }
        }
        return ticket
    }

    func redeem(_ ticket: String) -> Bool {
        guard PersonTicket.isValid(ticket) else { return false }
        let offered = Array(ticket.utf8)
        let now = clock.now
        return issued.withLock { issued in
            issued.removeAll { $0.expires <= now }
            guard let index = issued.firstIndex(where: { ToolTokenRegistry.constantTimeEquals($0.ticket, offered) }) else { return false }
            issued.remove(at: index)
            return true
        }
    }

    /// Outstanding unexpired tickets, for tests.
    var outstanding: Int {
        let now = clock.now
        return issued.withLock { $0.count { $0.expires > now } }
    }
}
