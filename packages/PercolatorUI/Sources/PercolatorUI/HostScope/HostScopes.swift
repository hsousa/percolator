import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One `HostScope` per host of a client without windows of its own to wire them (iOS, ADR 0002): made and started with
/// its host, replaced when the host's store is (a new route, a re-pairing), stopped and dropped with the host.
/// Notifications stay unposted (no centre, no kinds) until #438.
@MainActor @Observable
public final class HostScopes {
    private var scopes: [HostRef: HostScope] = [:]
    @ObservationIgnored private let hosts: HostsStore
    @ObservationIgnored private let isUITesting: Bool
    @ObservationIgnored private let viewing: ViewingWindows
    @ObservationIgnored private var isFollowing = false

    /// `viewing`: what the app's foreground scenes show, kept by the app.
    public init(hosts: HostsStore, isUITesting: Bool, viewing: ViewingWindows) {
        self.hosts = hosts
        self.isUITesting = isUITesting
        self.viewing = viewing
    }

    /// The host's scope; nil for a moment after a host is added or its store replaced, until `start`'s watch reconciles.
    public func scope(for ref: HostRef) -> HostScope? { scopes[ref] }

    /// Makes every host's scope and follows the hosts for as long as this object lives. Once.
    public func start() {
        guard !isFollowing else { return }
        isFollowing = true
        reconcile()
        follow()
    }

    /// Brings the scopes in line with the hosts.
    func reconcile() {
        let connections = hosts.hosts
        let known = Set(connections.map(\.ref))
        for (ref, scope) in scopes where !known.contains(ref) {
            scope.stop()
            scopes[ref] = nil
        }
        for connection in connections {
            let ref = connection.ref
            if let existing = scopes[ref] {
                if existing.connection === connection, existing.isCurrent { continue }
                existing.stop()
            }
            let viewing = self.viewing
            let scope = HostScope(
                connection: connection, isUITesting: isUITesting, viewing: { viewing.sessions(on: ref) }, kinds: { [] })
            connection.store.setVisibleSessions(viewing.sessions(on: ref))
            scopes[ref] = scope
            scope.start()
        }
    }

    /// Reconciles again whenever the hosts or one of their stores change.
    private func follow() {
        withObservationTracking {
            for connection in hosts.hosts { _ = connection.store }
        } onChange: { [weak self] in
            // Called before the change lands: reconcile once it has.
            Task { @MainActor [weak self] in
                guard let self else { return }
                reconcile()
                follow()
            }
        }
    }
}
