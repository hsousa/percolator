import Foundation
import PercolatorClient
import PercolatorProtocol

/// Connects to a stand-in daemon in this process (`DemoDaemon`): no network. Each connect makes a fresh one, so a demo's
/// state starts over with every launch (and every reconnect).
public struct DemoConnector: DaemonConnecting {
    public let clientKind: ClientKind
    private let clock: any Clock<Duration>

    public init(clientKind: ClientKind = .ios, clock: any Clock<Duration> = ContinuousClock()) {
        self.clientKind = clientKind
        self.clock = clock
    }

    public func connect() async throws -> any DaemonLink {
        // The real link: its client closing the transport stops the daemon. `DaemonStore.client` (agent and terminal
        // streams) needs this exact type.
        let (daemon, transport) = DemoDaemon.start(clock: clock)
        do {
            let (client, welcome) = try await DaemonClient.connect(transport: transport, clientKind: clientKind)
            return DaemonClientLink(client: client, welcome: welcome)
        } catch {
            await daemon.stop()
            throw error
        }
    }
}
