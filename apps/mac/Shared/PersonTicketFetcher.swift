import Foundation
import PercolatorProtocol
import Synchronization
import XPC

/// Asks the daemon's XPC rendezvous for a person ticket (ADR 0005): the app and the menu bar helper send it as
/// `Hello.personTicket`, fetched anew for every connect (`SocketConnector.personTicket`) with that connection's nonce
/// (#515, ADR 0007). The daemon checks this process's code signature and that this process opened the connection; any
/// failure (no rendezvous, refused peer, timeout, malformed answer) is nil and the connection stays unverified.
enum PersonTicketFetcher {
    static let defaultTimeout: Duration = .seconds(3)

    static func fetch(
        nonce: String, service: String = DaemonIdentity.personServiceName, timeout: Duration = defaultTimeout
    ) async -> String? {
        guard PersonTicket.isValid(nonce), let session = try? XPCSession(machService: service) else { return nil }
        defer { session.cancel(reason: "person ticket fetched") }
        let ticket = await withTaskGroup(of: String?.self) { group in
            group.addTask { await request(nonce: nonce, on: session) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            // A late or never-arriving reply ends with the session (its handler gets an error), so the group drains.
            session.cancel(reason: "person ticket fetch ended")
            group.cancelAll()
            return first
        }
        return ticket.flatMap { PersonTicket.isValid($0) ? $0 : nil }
    }

    /// One request; nil on any error. The reply handler runs exactly once (reply or error, incl. the session's cancel).
    private static func request(nonce: String, on session: XPCSession) async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                var message = XPCDictionary()
                message[PersonTicketRequest.nonceKey] = nonce
                session.send(message: message) { result in
                    let reply = try? result.get()
                    continuation.resume(returning: reply?[PersonTicketReply.ticketKey])
                }
            }
        } onCancel: {
            session.cancel(reason: "person ticket fetch cancelled")
        }
    }
}
