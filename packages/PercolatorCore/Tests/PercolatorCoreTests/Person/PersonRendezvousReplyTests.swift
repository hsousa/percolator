import Foundation
import Testing
import XPC
import PercolatorProtocol
@testable import PercolatorCore

/// #561: the rendezvous's reply reaches the asker. Its handler runs on an in-process anonymous listener (a MachService
/// only exists for a launchd job; the code requirement is checked by hand): the reply carries the ticket, and a refused
/// request still gets a reply (without one), never a broken connection. Returning a dictionary made with
/// `xpc_dictionary_create_reply` from the Swift handler interrupted the connection, so no app was ever verified.
@Suite(.timeLimit(.minutes(1))) struct PersonRendezvousReplyTests {
    private func ask(_ nonce: String, tickets: PersonTickets<ContinuousClock>) async throws -> Result<String?, XPCRichError> {
        let listener = XPCListener { PersonRendezvous.accept($0, tickets: tickets) }
        let session = try XPCSession(endpoint: listener.endpoint)
        defer {
            session.cancel(reason: "test done")
            listener.cancel()
        }
        var message = XPCDictionary()
        message[PersonTicketRequest.nonceKey] = nonce
        // The reply handler runs exactly once (reply or error); the session's cancel above comes after it.
        return await withCheckedContinuation { continuation in
            session.send(message: message) { result in
                continuation.resume(returning: result.map { reply -> String? in reply[PersonTicketReply.ticketKey] })
            }
        }
    }

    @Test func theTicketReachesTheAsker() async throws {
        let tickets = PersonTickets(clock: ContinuousClock())
        let me = try #require(PersonPeer.current)
        let connection = UUID()
        let nonce = tickets.open(connection: connection, peer: me)
        let ticket = try #require(try await ask(nonce, tickets: tickets).get())
        #expect(PersonTicket.isValid(ticket))
        #expect(tickets.redeem(ticket, connection: connection))
    }

    @Test func aRefusedRequestStillGetsAReplyWithoutATicket() async throws {
        let tickets = PersonTickets(clock: ContinuousClock())
        let other = PersonPeer(pid: 1, pidVersion: 1)
        let nonce = tickets.open(connection: UUID(), peer: other)
        #expect(try await ask(nonce, tickets: tickets).get() == nil)
    }
}
