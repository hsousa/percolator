import Foundation
import PercolatorProtocol

/// Composition root: wires paths → store → manager → handler → server.
public final class Daemon: Sendable {
    public let paths: PercolatorPaths
    public let hostID: HostID
    private let manager: SessionManager
    private let server: DaemonServer

    public init(paths: PercolatorPaths, version: String) async throws {
        try paths.createDirectories()
        let hostID = try HostIdentity.loadOrCreate(paths: paths)
        let store = StateStore(paths: paths)
        try await store.load()
        let hub = EventHub()
        let manager = SessionManager(
            store: store, hub: hub, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: paths),
            paths: paths, hostID: hostID
        )
        let handler = RequestHandler(manager: manager, store: store, hostID: hostID, daemonVersion: version)
        self.paths = paths
        self.hostID = hostID
        self.manager = manager
        self.server = DaemonServer(socketPath: paths.socket, handler: handler, hub: hub)
    }

    public func start() async throws {
        try await manager.reconcile()
        try await server.start()
    }

    public func stop() {
        server.stop()
    }
}
