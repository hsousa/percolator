import Foundation
import PercolatorClient
import PercolatorProtocol

/// Which of a host's delivered notifications a connect finds stale (#438). Pure; shared by every client.
///
/// Only live notifications (`NotificationContent.liveKey`: about a request) are judged; informational ones (finished,
/// reports, limits, slot and terminal notices) and anything without the marker (an older build's) never are.
/// - approval / question: stale unless the session (from the Welcome snapshot) still has that request pending.
/// - person: stale once older than the host's lifetime for it (it always ends by then). The pending list
///   is replayed after the Welcome, so a younger one is left to the in-process withdrawal.
/// - site: always stale (a 26.1 build's site approval; there are none since #1240).
public enum NotificationReconcile {
    /// What a live (request) notification is about (`NotificationContent.liveKey`).
    public enum Live: String, Sendable {
        case approval, question, person
        /// A 26.1 build's "Allow <site>?" banner (#321): nothing posts it any more (#1240), so it only ever goes.
        case site
    }

    /// The daemon's person approval lifetime (Core `PersonApprovals.lifetime`).
    public static let personLifetime: TimeInterval = 60

    public static func stale(
        delivered: [DeliveredNotification], host: HostRef, sessions: [SessionID: Session], now: Date
    ) -> [String] {
        delivered.filter { note in
            guard note.userInfo[NotificationClick.hostKey] == host.rawValue,
                  let live = note.userInfo[NotificationContent.liveKey].flatMap(Live.init(rawValue:)) else { return false }
            let age = now.timeIntervalSince(note.date)
            switch live {
            case .person: return age >= personLifetime
            case .site: return true
            case .approval, .question:
                guard let session = note.userInfo[NotificationClick.sessionKey].flatMap(SessionID.init(string:)),
                      let request = note.userInfo[NotificationAction.requestKey], !request.isEmpty else { return false }
                return !(sessions[session]?.agents.contains { $0.pendingRequest?.requestID == request } ?? false)
            }
        }.map(\.identifier)
    }
}
