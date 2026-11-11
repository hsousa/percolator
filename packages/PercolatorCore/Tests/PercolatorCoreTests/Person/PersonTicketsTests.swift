import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PersonTicketsTests {
    typealias Tickets = PersonTickets<ManualClock>

    @Test func anIssuedTicketIsWellFormedAndRedeemsOnce() {
        let tickets = Tickets(clock: ManualClock())
        let ticket = tickets.issue()
        #expect(PersonTicket.isValid(ticket))
        #expect(tickets.redeem(ticket))
        #expect(!tickets.redeem(ticket))
    }

    @Test func ticketsAreDistinct() {
        let tickets = Tickets(clock: ManualClock())
        #expect(tickets.issue() != tickets.issue())
    }

    @Test func anUnknownOrMalformedTicketIsRefusedAndSpendsNothing() {
        let tickets = Tickets(clock: ManualClock())
        _ = tickets.issue()
        #expect(!tickets.redeem(String(repeating: "a", count: PersonTicket.hexLength)))
        #expect(!tickets.redeem("not-a-ticket"))
        #expect(tickets.outstanding == 1)
    }

    @Test func aTicketExpiresAfterItsLifetime() {
        let clock = ManualClock()
        let tickets = Tickets(clock: clock)
        let late = tickets.issue()
        let onTime = tickets.issue()
        clock.advance(by: Tickets.lifetime - .milliseconds(1))
        #expect(tickets.redeem(onTime))
        clock.advance(by: .milliseconds(1))
        #expect(!tickets.redeem(late))
        #expect(tickets.outstanding == 0)
    }

    @Test func issuingPastCapacityDropsTheOldest() {
        let tickets = Tickets(clock: ManualClock())
        let oldest = tickets.issue()
        let next = tickets.issue()
        for _ in 0..<(Tickets.capacity - 1) { _ = tickets.issue() }
        #expect(tickets.outstanding == Tickets.capacity)
        #expect(!tickets.redeem(oldest))
        #expect(tickets.redeem(next))
    }

    @Test func anotherDaemonsTicketsAreRefused() {
        let ticket = Tickets(clock: ManualClock()).issue()
        let restarted = Tickets(clock: ManualClock())
        #expect(!restarted.redeem(ticket))
    }
}
