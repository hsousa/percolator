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
    /// A `.tool` client's session token (#258); nil for every other client.
    public let token: String?

    public init(socket: URL = PercolatorHome.socket(), clientKind: ClientKind = .mac, token: String? = nil) {
        self.socket = socket
        self.clientKind = clientKind
        self.token = token
    }

    /// A socket path too long to dial throws `SocketPathTooLongError` (permanent); every other failure as thrown.
    public func connect() async throws -> any DaemonLink {
        do {
            let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: clientKind, token: token)
            return DaemonClientLink(client: client, welcome: welcome)
        } catch FramedConnectionError.socketPathTooLong(let path, let bytes, let limit) {
            throw SocketPathTooLongError(path: path, bytes: bytes, limit: limit)
        }
    }
}

/// `FramedConnectionError.socketPathTooLong` as a connect failure retrying can't fix (only a shorter `PERCOLATOR_HOME`
/// does): `DaemonStore` goes `.blocked(reason:)` with this message instead of reconnecting forever.
public struct SocketPathTooLongError: PermanentConnectError, LocalizedError, CustomStringConvertible, Equatable {
    public let path: String
    public let bytes: Int
    public let limit: Int

    public init(path: String, bytes: Int, limit: Int) {
        self.path = path
        self.bytes = bytes
        self.limit = limit
    }

    public var errorDescription: String? { description }
    public var description: String {
        FramedConnectionError.socketPathTooLong(path: path, bytes: bytes, limit: limit).errorDescription ?? "socket path is too long"
    }
}
