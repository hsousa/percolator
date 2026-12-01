import Foundation
import Observation
import os
import PercolatorProtocol

/// Ties the phone's push pieces together (ADR 0033, #1128): for every paired host, the wish its store sends
/// (`DaemonStore.setPush`) from the settings, the relay id and that host's key. Re-applied whenever one of them, the
/// host list or a host's store changes (`start()`).
@MainActor
public final class PushCoordinator {
    public let settings: PushSettingsStore
    public let registration: PushRelayRegistration
    private let hosts: HostsStore
    private let keys: PushHostKeys
    private var watch: Task<Void, Never>?
    private static let logger = Logger(subsystem: "dev.percolator.client", category: "push")

    public init(hosts: HostsStore, settings: PushSettingsStore, registration: PushRelayRegistration, keys: PushHostKeys) {
        self.hosts = hosts
        self.settings = settings
        self.registration = registration
        self.keys = keys
    }

    /// Applies now and after every change, until `stop()`.
    public func start() {
        guard watch == nil else { return }
        apply()
        let changes = Observations { @MainActor [weak self] in self?.inputs }
        watch = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                apply()
            }
        }
    }

    public func stop() {
        watch?.cancel()
        watch = nil
    }

    /// What `apply` reads; observed, so a change re-applies.
    private struct Inputs: Equatable {
        var settings: PushSettings
        var deviceID: String?
        var stores: [String: ObjectIdentifier]
    }

    private var inputs: Inputs {
        Inputs(
            settings: settings.value, deviceID: registration.deviceID,
            stores: Dictionary(hosts.remotes.compactMap { connection in
                connection.remote.map { ($0.id, ObjectIdentifier(connection.store)) }
            }, uniquingKeysWith: { first, _ in first }))
    }

    /// Each remote host's wish: off while push is off; unknown (nothing sent) until the relay gave an id; else register
    /// with this host's key (made on first use), the settings' kinds and its mute.
    public func apply() {
        let value = settings.value
        let relay = registration.target.relay
        let deviceID = registration.deviceID
        for connection in hosts.remotes {
            guard let host = connection.remote else { continue }
            connection.store.setPush(wish(for: host.id, settings: value, relay: relay, deviceID: deviceID))
            // #1127: the phone holds a host link only in the foreground, so each connect says it is in use (the host
            // stops pushing to it until a Mac reports input again). Sent after every connect, never while away.
            connection.store.setActivity(ClientActivityParams(state: .active))
        }
        // A removed host's mute goes with it.
        let known = Set(hosts.remotes.compactMap(\.remote?.id))
        for muted in value.mutedHosts where !known.contains(muted) { settings.forget(host: muted) }
    }

    private func wish(for host: String, settings: PushSettings, relay: String, deviceID: String?) -> PushWanted {
        guard settings.enabled else { return .off }
        guard let deviceID else { return .unknown }
        do {
            let key = try keys.key(for: host)
            return .on(PushRegisterParams(
                relay: relay, id: deviceID, key: key.base64EncodedString(), kinds: settings.kinds,
                muted: settings.mutedHosts.contains(host)))
        } catch {
            Self.logger.error("push key for host \(host, privacy: .public) unavailable: \(error)")
            return .unknown
        }
    }
}
