import Foundation
import PercolatorProtocol

/// One live connection to a daemon, as `DaemonStore` sees it. `DaemonClient` is the real one; tests script their own.
public protocol DaemonLink: Sendable {
    var welcome: Welcome { get }
    /// Ends when the connection is lost.
    var events: AsyncStream<SequencedEvent> { get }
    func request(_ request: Request) async throws -> Response
    func close() async
}

/// Opens a connection and completes the handshake. A `ProtocolError` with code `versionMismatch` means the daemon is
/// the wrong version.
public protocol DaemonConnecting: Sendable {
    func connect() async throws -> any DaemonLink
}

public struct DaemonClientLink: DaemonLink {
    public let client: DaemonClient
    public let welcome: Welcome

    public init(client: DaemonClient, welcome: Welcome) {
        self.client = client
        self.welcome = welcome
    }

    public var events: AsyncStream<SequencedEvent> { client.events }
    public func request(_ request: Request) async throws -> Response { try await client.request(request) }
    public func close() async { await client.close() }
}

/// Connects to the daemon's Unix socket (the Debug or Release one, by `PercolatorHome`).
public struct SocketConnector: DaemonConnecting {
    public let socket: URL
    public let clientKind: ClientKind

    public init(socket: URL = PercolatorHome.socket(), clientKind: ClientKind = .mac) {
        self.socket = socket
        self.clientKind = clientKind
    }

    public func connect() async throws -> any DaemonLink {
        let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: clientKind)
        return DaemonClientLink(client: client, welcome: welcome)
    }
}
