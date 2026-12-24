import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Connected notifications (#438): the system centre (or, under `-UITesting`, the recording stand-in) handed to every
/// host's scope, person approvals posted app-wide, and every response answered (PercolatorUI `ApprovalResponder`) or
/// routed (a tap: `PendingRoutes`, taken by a scene once its host has the session). Kinds come from the push settings
/// (`PushSettings.connectedKinds`, wired in `AppModel`). Rules live in Client/PercolatorUI; this only wires them.
@MainActor
final class IOSNotifications {
    let routes: PendingRoutes
    #if DEBUG
    /// The UI tests' stand-in centre (`-UITesting`); nil with the system's.
    let recorder: RecordingNotificationCenter?
    #endif
    private let isUITesting: Bool
    private var center: (any NotificationPosting)?
    private let hosts: HostsStore
    private let scopes: HostScopes
    private let lifecycle: HostsLifecycle
    private let settings: PushSettingsStore
    private let personNotifier = PersonApprovalNotifier()
    /// What each scene shows of person approvals (#1141): a request on screen (or next) isn't notified.
    let personScenes = PersonApprovalScenes()
    private var personWatch: Task<Void, Never>?

    init(
        hosts: HostsStore, scopes: HostScopes, lifecycle: HostsLifecycle, settings: PushSettingsStore, routes: PendingRoutes,
        isUITesting: Bool
    ) {
        self.hosts = hosts
        self.scopes = scopes
        self.lifecycle = lifecycle
        self.settings = settings
        self.routes = routes
        self.isUITesting = isUITesting
        #if DEBUG
        recorder = isUITesting ? RecordingNotificationCenter() : nil
        #endif
    }

    /// At launch, before any scene: a tap or action that launched the app arrives right after.
    func start() {
        var center: any NotificationPosting = NullNotificationCenter()
        #if DEBUG
        if let recorder { center = recorder }
        #endif
        if !isUITesting {
            center = UserNotificationCenter(answersPersonApprovals: true) { [weak self] action in await self?.handle(action) }
        }
        self.center = center
        scopes.useCenter(center)
        personNotifier.useCenter(center)
        followPersonApprovals()
    }

    /// One response: a tap routes, an action answers on its host's store. With the app in the background (suspended, or
    /// launched for this action) the host's link is held just for the answer (#1130); iOS lets this run for about 30 s,
    /// the responder gives up at 20 s and posts a follow-up.
    func handle(_ action: NotificationAction) async {
        let responder = ApprovalResponder(
            resolve: { [weak self] ref in self?.scopes.scope(for: ref)?.store }, center: center ?? NullNotificationCenter(),
            hold: { [weak self] ref in self?.lifecycle.holdLink(ref) },
            hostName: { [weak self] ref in self?.hosts.connection(for: ref)?.name })
        guard let click = await responder.perform(action) else { return }
        switch click {
        case .session(let target, let agent): routes.requestSelection(target, agent: agent)
        case .personApproval(let host): routes.requestHost(host)
        case .pairing: break
        }
    }

    /// Every host's pending person approvals (#482), posted while the Needs you group is on and the host isn't muted,
    /// unless an active scene shows them or will next (its sheet, #1141: `PersonApprovalNotices.visibleHosts`).
    private func followPersonApprovals() {
        typealias State = ([HostRef: [PersonApprovalRequest]], [HostRef: String], Set<HostRef>)
        let states = Observations { [weak self] () -> State? in
            guard let self else { return nil }
            // In the background only a notification answer's held link connects (#1130): its Welcome empties and
            // replays the list, which would remove and post every delivered person approval again. The foreground's
            // first state catches up.
            guard !lifecycle.inBackground else { return ([:], [:], []) }
            let value = settings.value
            var pending: [HostRef: [PersonApprovalRequest]] = [:]
            var names: [HostRef: String] = [:]
            for host in hosts.remotes {
                guard let id = host.remote?.id, value.notifiesPersonApprovals(host: id) else { continue }
                pending[host.ref] = host.store.pendingPersonApprovals
                names[host.ref] = host.name
            }
            let visible = PersonApprovalNotices.visibleHosts(
                windows: personScenes.windows, appActive: true, pending: pending)
            return (pending, names, visible)
        }
        personWatch = Task { [weak self] in
            for await state in states {
                guard let self, let (pending, names, visible) = state else { return }
                if lifecycle.inBackground { continue }
                await personNotifier.update(pending: pending, hostNames: names, visible: visible)
            }
        }
    }
}
