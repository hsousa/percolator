import Foundation
import LightweightCodeRequirements
import PercolatorProtocol
import XPC

/// Listens on the LaunchAgent's MachService and hands each message from a peer that meets `requirement` a fresh ticket.
/// XPC drops messages from any other peer before they reach the handler. Verified by hand / env-gated: a MachService
/// only exists for a launchd job.
final class PersonRendezvous: Sendable {
    private let listener: XPCListener

    init(service: String, requirement: PersonRequirement, tickets: PersonTickets<ContinuousClock>) throws {
        let peer = XPCPeerRequirement.codeRequirement(try requirement.codeRequirement())
        listener = try XPCListener(service: service, requirement: peer) { request in
            request.accept { (_: PersonTicketRequest) -> (any Encodable)? in
                PersonConnections.logger.info("issued a person ticket")
                return PersonTicketReply(ticket: tickets.issue())
            }
        }
    }

    func cancel() {
        listener.cancel()
    }
}
