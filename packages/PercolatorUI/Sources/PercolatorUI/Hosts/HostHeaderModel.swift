import Foundation
import PercolatorClient
import PercolatorProtocol

/// The iOS sessions list's header (#434): the shown host's name and a status line (its dot's word, plus the live
/// session count while connected). `state` decides whether the list or the host's state shows below it.
public struct HostHeaderModel: Equatable {
    public let name: String
    public let dot: StatusDot
    public let status: String
    public let state: HostStateModel

    @MainActor public init(_ host: HostConnection) {
        state = HostStateModel(host)
        name = host.name
        dot = HostButtonModel.dot(for: state)
        let sessions = host.store.sidebarSessions.count { $0.status != .archived }
        status = Self.status(dot: dot, sessions: sessions)
    }

    public static func status(dot: StatusDot, sessions: Int) -> String {
        guard dot == .connected else { return dot.label }
        let count = switch sessions {
        case 0: String(localized: "No sessions", bundle: #bundle)
        case 1: String(localized: "1 session", bundle: #bundle)
        default: String(localized: "\(sessions) sessions", bundle: #bundle)
        }
        return "\(dot.label) · \(count)"
    }
}

/// Rules of the iOS sessions list that aren't drawing.
public enum SessionsListRules {
    /// Showing a session clears its unread mark (the daemon keeps it until `markSeen` or a new turn), only while the app is
    /// in front: a backgrounded app isn't being read.
    public static func marksSeen(_ session: Session?, isActive: Bool) -> Bool {
        isActive && session?.unread == true
    }
}
