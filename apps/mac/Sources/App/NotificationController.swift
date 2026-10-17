import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

struct NotificationContent: Equatable, Sendable {
    let sessionID: SessionID
    let title: String
    let body: String

    static func make(from notification: SessionNotification) -> NotificationContent {
        let title = notification.projectName.isEmpty
            ? notification.sessionName : "\(notification.projectName) · \(notification.sessionName)"
        let body: String
        switch notification.kind {
        case .waiting: body = String(localized: "Waiting for you.")
        case .finished: body = String(localized: "Finished.")
        case .stopped: body = notification.detail ?? String(localized: "Stopped.")
        }
        return NotificationContent(sessionID: notification.sessionID, title: title, body: body)
    }
}

/// What the controller needs from the system's notification centre. `UserNotificationCenter` is the real one.
protocol NotificationPosting: Sendable {
    func requestAuthorization() async
    /// One notification per session at a time: a later one for the same session replaces the earlier.
    func post(_ content: NotificationContent) async
    func removeDelivered(for session: SessionID) async
}

/// Turns the store's session changes into notifications and keeps the unread flag honest: whatever a window is
/// showing is read. Decisions are `NotificationPolicy`'s; this only observes, posts and tells the daemon. The daemon
/// clears `unread` only on `markSeen` or a new turn, so every snapshot re-reads what is being viewed: a turn that
/// ends while the session is on screen flips `unread` and is cleared again here.
@MainActor
final class NotificationController {
    private var center: any NotificationPosting
    private let projects: @MainActor () -> [Project]
    private let viewing: @MainActor () -> Set<SessionID>
    private let markSeen: @MainActor (SessionID) async -> Void
    private var previous: [SessionID: Session]?
    private var task: Task<Void, Never>?

    init(
        center: any NotificationPosting = NullNotificationCenter(),
        projects: @escaping @MainActor () -> [Project],
        viewing: @escaping @MainActor () -> Set<SessionID>,
        markSeen: @escaping @MainActor (SessionID) async -> Void
    ) {
        self.center = center
        self.projects = projects
        self.viewing = viewing
        self.markSeen = markSeen
    }

    /// Swaps in the real centre once the app can handle its clicks.
    func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// Asks for permission once and follows `store`'s sessions from now on.
    func observe(_ store: DaemonStore) {
        guard task == nil else { return }
        // Observing starts at once: a pending permission prompt must not delay the baseline.
        task = Task { [weak self] in
            Task { await self?.center.requestAuthorization() }
            for await (connection, sessions) in Observations({ (store.connection, store.sessionsByID) }) {
                guard let self else { return }
                if case .connected = connection {
                    await self.sync(sessions)
                } else {
                    // The next Welcome replaces every session wholesale: what changed meanwhile is baseline, not news.
                    self.resetBaseline()
                }
            }
        }
    }

    /// Forgets the last snapshot, so the next `sync` is a baseline again (nothing is posted for it).
    func resetBaseline() { previous = nil }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Applies one new snapshot of the sessions: posts what is news, then reads what is being looked at.
    func sync(_ current: [SessionID: Session]) async {
        let shown = viewing()
        let news = NotificationPolicy.notifications(from: previous, to: current, projects: projects(), viewing: shown)
        previous = current
        for notification in news { await center.post(NotificationContent.make(from: notification)) }
        await read(shown, in: current)
    }

    /// A window started (or stopped) showing a session, or the app became active.
    func viewingChanged(_ current: [SessionID: Session]) async {
        await read(viewing(), in: current)
    }

    private func read(_ shown: Set<SessionID>, in current: [SessionID: Session]) async {
        for id in shown {
            await center.removeDelivered(for: id)
            if current[id]?.unread == true { await markSeen(id) }
        }
    }
}
