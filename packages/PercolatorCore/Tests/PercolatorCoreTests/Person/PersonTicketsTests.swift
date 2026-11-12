import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Tickets bound to the socket connection they were asked for (ADR 0005, #515, ADR 0007): a nonce per connection, a
/// ticket only for an XPC sender that is the connection's accept-time peer, redeemed only on that connection.
@Suite(.timeLimit(.minutes(1))) struct PersonTicketsTests {
    typealias Tickets = PersonTickets<ManualClock>

    static let app = PersonPeer(pid: 501, pidVersion: 7)

    /// A connection opened by `app`, its nonce and a ticket issued for it.
    private func issued(_ tickets: Tickets, peer: PersonPeer = app) throws -> (connection: UUID, ticket: String) {
        let connection = UUID()
        let nonce = tickets.open(connection: connection, peer: peer)
        return (connection, try #require(tickets.issue(nonce: nonce, from: peer)))
    }

    @Test func aNonceIsWellFormedAndDistinctPerConnection() {
        let tickets = Tickets(clock: ManualClock())
        let first = tickets.open(connection: UUID(), peer: Self.app)
        let second = tickets.open(connection: UUID(), peer: Self.app)
        #expect(PersonTicket.isValid(first) && PersonTicket.isValid(second))
        #expect(first != second)
    }

    @Test func anIssuedTicketIsWellFormedAndRedeemsOnceOnItsConnection() throws {
        let tickets = Tickets(clock: ManualClock())
        let (connection, ticket) = try issued(tickets)
        #expect(PersonTicket.isValid(ticket))
        #expect(tickets.redeem(ticket, connection: connection))
        #expect(!tickets.redeem(ticket, connection: connection))
    }

    /// The relay (#515): a ticket asked for connection A, presented on connection B, is refused and spent.
    @Test func aTicketForOneConnectionIsRefusedOnAnother() throws {
        let tickets = Tickets(clock: ManualClock())
        let (connection, ticket) = try issued(tickets)
        let other = UUID()
        _ = tickets.open(connection: other, peer: Self.app)
        #expect(!tickets.redeem(ticket, connection: other))
        #expect(!tickets.redeem(ticket, connection: connection))
        #expect(tickets.outstanding == 0)
    }

    /// The XPC sender must be the process that connected: another pid, or the same pid after an exec (new pidversion), is
    /// refused, and the nonce is spent either way.
    @Test(arguments: [PersonPeer(pid: 502, pidVersion: 7), PersonPeer(pid: 501, pidVersion: 8)])
    func aSenderThatIsNotTheSocketPeerIsRefused(sender: PersonPeer) {
        let tickets = Tickets(clock: ManualClock())
        let nonce = tickets.open(connection: UUID(), peer: Self.app)
        #expect(tickets.issue(nonce: nonce, from: sender) == nil)
        #expect(tickets.issue(nonce: nonce, from: Self.app) == nil)
        #expect(tickets.outstanding == 0)
    }

    /// A connection whose peer the kernel wouldn't name can't be the person.
    @Test func aConnectionWithoutAKnownPeerGetsNoTicket() {
        let tickets = Tickets(clock: ManualClock())
        let nonce = tickets.open(connection: UUID(), peer: nil)
        #expect(tickets.issue(nonce: nonce, from: Self.app) == nil)
    }

    @Test func reopeningAConnectionReplacesItsNonce() {
        let tickets = Tickets(clock: ManualClock())
        let connection = UUID()
        let old = tickets.open(connection: connection, peer: Self.app)
        let new = tickets.open(connection: connection, peer: Self.app)
        #expect(tickets.openNonces == 1)
        #expect(tickets.issue(nonce: old, from: Self.app) == nil)
        #expect(tickets.issue(nonce: new, from: Self.app) != nil)
    }

    @Test func aNonceIsSingleUse() throws {
        let tickets = Tickets(clock: ManualClock())
        let connection = UUID()
        let nonce = tickets.open(connection: connection, peer: Self.app)
        #expect(tickets.issue(nonce: nonce, from: Self.app) != nil)
        #expect(tickets.issue(nonce: nonce, from: Self.app) == nil)
    }

    /// A nonce from another connection only ever gets that connection's ticket, never one for the asker's own.
    @Test func aNonceFromAnotherConnectionYieldsATicketOnlyForThatConnection() throws {
        let tickets = Tickets(clock: ManualClock())
        let mine = UUID(), theirs = UUID()
        _ = tickets.open(connection: mine, peer: Self.app)
        let theirNonce = tickets.open(connection: theirs, peer: Self.app)
        let ticket = try #require(tickets.issue(nonce: theirNonce, from: Self.app))
        #expect(!tickets.redeem(ticket, connection: mine))
    }

    @Test func anUnknownOrMalformedNonceGetsNoTicket() {
        let tickets = Tickets(clock: ManualClock())
        _ = tickets.open(connection: UUID(), peer: Self.app)
        #expect(tickets.issue(nonce: String(repeating: "a", count: PersonTicket.hexLength), from: Self.app) == nil)
        #expect(tickets.issue(nonce: "not-a-nonce", from: Self.app) == nil)
        #expect(tickets.openNonces == 1)
    }

    /// Closing a connection (its hello is done, or it ended) voids its nonce and its unredeemed tickets.
    @Test func closingAConnectionVoidsItsNonceAndTickets() throws {
        let tickets = Tickets(clock: ManualClock())
        let (connection, ticket) = try issued(tickets)
        let other = UUID()
        let nonce = tickets.open(connection: other, peer: Self.app)
        tickets.close(connection: connection)
        tickets.close(connection: other)
        #expect(!tickets.redeem(ticket, connection: connection))
        #expect(tickets.issue(nonce: nonce, from: Self.app) == nil)
        #expect(tickets.openNonces == 0 && tickets.outstanding == 0)
    }

    @Test func anUnknownOrMalformedTicketIsRefusedAndSpendsNothing() throws {
        let tickets = Tickets(clock: ManualClock())
        let (connection, _) = try issued(tickets)
        #expect(!tickets.redeem(String(repeating: "a", count: PersonTicket.hexLength), connection: connection))
        #expect(!tickets.redeem("not-a-ticket", connection: connection))
        #expect(tickets.outstanding == 1)
    }

    @Test func aTicketExpiresAfterItsLifetime() throws {
        let clock = ManualClock()
        let tickets = Tickets(clock: clock)
        let late = try issued(tickets)
        let onTime = try issued(tickets)
        clock.advance(by: Tickets.lifetime - .milliseconds(1))
        #expect(tickets.redeem(onTime.ticket, connection: onTime.connection))
        clock.advance(by: .milliseconds(1))
        #expect(!tickets.redeem(late.ticket, connection: late.connection))
        #expect(tickets.outstanding == 0)
    }

    @Test func issuingPastCapacityDropsTheOldest() throws {
        let tickets = Tickets(clock: ManualClock())
        let oldest = try issued(tickets)
        let next = try issued(tickets)
        for _ in 0..<(Tickets.capacity - 1) { _ = try issued(tickets) }
        #expect(tickets.outstanding == Tickets.capacity)
        #expect(!tickets.redeem(oldest.ticket, connection: oldest.connection))
        #expect(tickets.redeem(next.ticket, connection: next.connection))
    }

    @Test func anotherDaemonsTicketsAreRefused() throws {
        let (connection, ticket) = try issued(Tickets(clock: ManualClock()))
        let restarted = Tickets(clock: ManualClock())
        _ = restarted.open(connection: connection, peer: Self.app)
        #expect(!restarted.redeem(ticket, connection: connection))
    }

    /// The rendezvous's decision (the XPC glue around it is checked by hand): a ticket only with a nonce and a sender,
    /// and only for the connection's peer.
    @Test func theRendezvousIssuesOnlyForANonceFromTheConnectionsPeer() {
        let tickets = Tickets(clock: ManualClock())
        let first = tickets.open(connection: UUID(), peer: Self.app)
        #expect(PersonRendezvous.ticket(nonce: nil, sender: Self.app, tickets: tickets) == nil)
        #expect(PersonRendezvous.ticket(nonce: first, sender: nil, tickets: tickets) == nil)
        #expect(PersonRendezvous.ticket(nonce: first, sender: PersonPeer(pid: 9, pidVersion: 9), tickets: tickets) == nil)
        let second = tickets.open(connection: UUID(), peer: Self.app)
        #expect(PersonRendezvous.ticket(nonce: second, sender: Self.app, tickets: tickets).map(PersonTicket.isValid) == true)
    }

    /// No public API reads an XPC message's audit token; the SPI must still resolve, or no ticket is ever issued.
    @Test func theAuditTokenSPIResolves() {
        #expect(AuditToken.isAvailable)
    }

    /// This process's own audit token, the identity a socket it connects shows at accept.
    @Test func theCurrentPeerIsThisProcess() {
        #expect(PersonPeer.current?.pid == getpid())
    }
}
