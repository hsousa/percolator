import Foundation
import OSLog
import PercolatorProtocol
import Synchronization
import XPC

/// Asks the daemon's XPC rendezvous for a person ticket (ADR 0005): the app and the menu bar helper send it as
/// `Hello.personTicket`, fetched anew for every connect (`SocketConnector.personTicket`) with that connection's nonce
/// (#515, ADR 0007). The daemon checks this process's code signature and that this process opened the connection; any
/// failure (no rendezvous, refused peer, timeout, malformed answer) is nil and the connection stays unverified. Each
/// failure's reason goes to the system log (#561).
enum PersonTicketFetcher {
    static let defaultTimeout: Duration = .seconds(3)
    static let logger = Logger(subsystem: "dev.percolator.client", category: "person")

    private enum Outcome: Sendable {
        case ticket(String)
        case failed
        case timedOut
    }

    static func fetch(
        nonce: String, service: String = DaemonIdentity.personServiceName, timeout: Duration = defaultTimeout
    ) async -> String? {
        guard PersonTicket.isValid(nonce) else {
            logger.error("not asking for a person ticket: the daemon's nonce is malformed")
            return nil
        }
        let session: XPCSession
        do {
            session = try XPCSession(machService: service)
        } catch {
            logger.error("no person rendezvous at \(service, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        defer { session.cancel(reason: "person ticket fetched") }
        // Set before this fetch cancels the session: the reply handler's error after that is ours, not a failure.
        let ended = Ended()
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask { await request(nonce: nonce, on: session, ended: ended) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .failed
            // A late or never-arriving reply ends with the session (its handler gets an error), so the group drains.
            ended.flag.withLock { $0 = true }
            session.cancel(reason: "person ticket fetch ended")
            group.cancelAll()
            return first
        }
        switch outcome {
        case .ticket(let ticket) where PersonTicket.isValid(ticket):
            return ticket
        case .ticket:
            logger.error("the person rendezvous answered a malformed ticket")
        case .timedOut:
            logger.error("the person rendezvous didn't answer within \(String(describing: timeout), privacy: .public)")
        case .failed:
            break
        }
        return nil
    }

    /// One request; `.failed` (logged) on an error or a reply without a ticket. The reply handler runs exactly once
    /// (reply or error, incl. the session's cancel).
    /// The fetch is over and cancelled its session (shared with the reply handler).
    private final class Ended: Sendable {
        let flag = Mutex(false)
    }

    private static func request(nonce: String, on session: XPCSession, ended: Ended) async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                var message = XPCDictionary()
                message[PersonTicketRequest.nonceKey] = nonce
                session.send(message: message) { result in
                    switch result {
                    case .success(let reply):
                        if let ticket: String = reply[PersonTicketReply.ticketKey] {
                            continuation.resume(returning: .ticket(ticket))
                        } else {
                            logger.error("the person rendezvous refused a ticket: not the app it accepts, or not this connection's nonce")
                            continuation.resume(returning: .failed)
                        }
                    case .failure(let error):
                        if !ended.flag.withLock({ $0 }) {
                            logger.error("the person rendezvous failed: \(String(describing: error), privacy: .public)")
                        }
                        continuation.resume(returning: .failed)
                    }
                }
            }
        } onCancel: {
            session.cancel(reason: "person ticket fetch cancelled")
        }
    }
}
