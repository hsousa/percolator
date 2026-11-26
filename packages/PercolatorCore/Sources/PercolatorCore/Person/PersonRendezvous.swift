import Darwin
import Foundation
import LightweightCodeRequirements
import PercolatorProtocol
import XPC
import os

/// Listens on the LaunchAgent's MachService and trades a message's connection nonce for a ticket bound to that
/// connection (`PersonTickets.issue`), only when the message's sender is the connection's accept-time peer (#515, ADR
/// 0007). XPC drops messages from a peer that doesn't meet `requirement` before they reach the handler. Verified by hand
/// / env-gated: a MachService only exists for a launchd job.
final class PersonRendezvous: Sendable {
    private let listener: XPCListener

    /// Thrown when this OS has no `xpc_dictionary_get_audit_token`: no sender could ever be matched, so no rendezvous
    /// starts (the daemon's start-up logs it once) rather than one refusing every request.
    struct NoAuditToken: Error, CustomStringConvertible {
        var description: String { "xpc_dictionary_get_audit_token is unavailable: no person tickets (#515)" }
    }

    init(service: String, requirement: PersonRequirement, tickets: PersonTickets<ContinuousClock>) throws {
        guard AuditToken.isAvailable else { throw NoAuditToken() }
        let peer = XPCPeerRequirement.codeRequirement(try requirement.codeRequirement())
        listener = try XPCListener(service: service, requirement: peer) { request in
            Self.accept(request, tickets: tickets)
        }
    }

    /// Accepts one asker's session (the listener's code requirement already passed). Separate so tests run it on an
    /// anonymous listener.
    static func accept(_ request: XPCListener.IncomingSessionRequest, tickets: PersonTickets<ContinuousClock>) -> XPCListener.IncomingSessionRequest.Decision {
        request.accept { (message: XPCDictionary) -> XPCDictionary? in
            Self.answer(message, tickets: tickets)
        }
    }

    /// The reply to one request: a ticket under `PersonTicketReply.ticketKey`, or none when refused. A PLAIN dictionary:
    /// the Swift handler makes the reply from it; one made with `xpc_dictionary_create_reply` interrupts the asker's
    /// connection, so no ticket ever arrived (#561).
    private static func answer(_ message: XPCDictionary, tickets: PersonTickets<ContinuousClock>) -> XPCDictionary? {
        var answer = XPCDictionary()
        let nonce: String? = message[PersonTicketRequest.nonceKey]
        let sender = message.withUnsafeUnderlyingDictionary { AuditToken.sender(of: $0) }
        if let ticket = ticket(nonce: nonce, sender: sender, tickets: tickets) {
            answer[PersonTicketReply.ticketKey] = ticket
        }
        return answer
    }

    /// The ticket for a request carrying `nonce` from `sender`, or nil (logged) when either is missing or refused.
    static func ticket<C: Clock>(nonce: String?, sender: PersonPeer?, tickets: PersonTickets<C>) -> String? {
        guard let nonce, let sender else {
            PersonConnections.logger.notice("refused a person ticket request without a nonce or sender")
            return nil
        }
        guard let ticket = tickets.issue(nonce: nonce, from: sender) else {
            PersonConnections.logger.notice("refused a person ticket: pid \(sender.pid, privacy: .public) is not that connection's peer")
            return nil
        }
        PersonConnections.logger.info("issued a person ticket")
        return ticket
    }

    func cancel() {
        listener.cancel()
    }
}

/// The sender of an XPC message, from its audit token (captured at send time). `xpc_dictionary_get_audit_token` is SPI
/// (no public Swift or C API gives a message's token, ADR 0007), looked up at run time: missing = no sender = no ticket.
enum AuditToken {
    private typealias GetAuditToken = @convention(c) (xpc_object_t, UnsafeMutablePointer<audit_token_t>) -> Void

    private static let getAuditToken: GetAuditToken? = {
        // RTLD_DEFAULT ((void *)-2) isn't imported into Swift.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "xpc_dictionary_get_audit_token") else { return nil }
        return unsafeBitCast(symbol, to: GetAuditToken.self)
    }()

    static var isAvailable: Bool { getAuditToken != nil }

    static func sender(of message: xpc_object_t) -> PersonPeer? {
        guard let getAuditToken else { return nil }
        var token = audit_token_t()
        getAuditToken(message, &token)
        let peer = PersonPeer(token: token)
        return peer.pid > 0 ? peer : nil
    }
}
