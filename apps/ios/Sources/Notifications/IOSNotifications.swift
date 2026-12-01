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
    private let settings: PushSettingsStore
    private let personNotifier = PersonApprovalNotifier()
    private var personWatch: Task<Void, Never>?

    init(hosts: HostsStore, scopes: HostScopes, settings: PushSettingsStore, routes: PendingRoutes, isUITesting: Bool) {
        self.hosts = hosts
        self.scopes = scopes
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

    /// One response: a tap routes, an action answers on its host's store.
    func handle(_ action: NotificationAction) async {
        let responder = ApprovalResponder(
            resolve: { [weak self] ref in self?.scopes.scope(for: ref)?.store }, center: center ?? NullNotificationCenter())
        guard let click = await responder.perform(action) else { return }
        switch click {
        case .session(let target): routes.requestSelection(target)
        case .personApproval(let host): routes.requestHost(host)
        case .pairing: break
        }
    }

    /// Every host's pending person approvals (#482), posted while the Needs you group is on and the host isn't muted.
    /// iOS has no person sheet: nothing is ever "visible", the notification is where they are answered.
    private func followPersonApprovals() {
        let states = Observations { [weak self] () -> ([HostRef: [PersonApprovalRequest]], [HostRef: String])? in
            guard let self else { return nil }
            let value = settings.value
            var pending: [HostRef: [PersonApprovalRequest]] = [:]
            var names: [HostRef: String] = [:]
            for host in hosts.remotes {
                guard let id = host.remote?.id, value.notifiesPersonApprovals(host: id) else { continue }
                pending[host.ref] = host.store.pendingPersonApprovals
                names[host.ref] = host.name
            }
            return (pending, names)
        }
        personWatch = Task { [weak self] in
            for await state in states {
                guard let self, let (pending, names) = state else { return }
                await personNotifier.update(pending: pending, hostNames: names, visible: [])
            }
        }
    }
}
