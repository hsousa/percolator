import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// `AutoForwarders`' ports (#278) from the host's shared `PortsSession`s: a follow holds the session's registry entry (so the
/// daemon polls `lsof`) and yields its ports on every `servers` change while live; the release gives the entry back.
@MainActor
final class PortsAutoForwardSource: AutoForwardPortSource {
    private let registry: PortsSessionRegistry

    init(registry: PortsSessionRegistry) {
        self.registry = registry
    }

    /// Pure: the snapshot a session's ports give, nil while not `.live`: `.loading` has none yet, `.unavailable` clears
    /// `servers`, and `.reconnecting` keeps the last list, so leases survive both until the next live snapshot.
    nonisolated static func snapshot(phase: PortsSession.Phase, servers: [DiscoveredServer]) -> Set<UInt16>? {
        guard phase == .live else { return nil }
        return AutoForwarders.ports(of: servers)
    }

    func follow(_ session: SessionID) -> AutoForwardFollow {
        let ports = registry.acquire(session)
        let changes = Observations { Self.snapshot(phase: ports.phase, servers: ports.servers) }
        let (stream, continuation) = AsyncStream.makeStream(of: Set<UInt16>.self, bufferingPolicy: .bufferingNewest(1))
        let pump = Task {
            for await snapshot in changes {
                if let snapshot { continuation.yield(snapshot) }
            }
            continuation.finish()
        }
        // Idempotent: a second call must not take another follow's use of the shared registry entry.
        let once = ReleaseOnce()
        return AutoForwardFollow(ports: stream) { [registry] in
            guard !once.released else { return }
            once.released = true
            pump.cancel()
            continuation.finish()
            registry.release(session)
        }
    }

    @MainActor private final class ReleaseOnce {
        var released = false
    }
}
