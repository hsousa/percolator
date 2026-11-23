import Foundation
import OSLog
import PercolatorProtocol

/// One live connection to a daemon, as `DaemonStore` sees it. `DaemonClient` is the real one; tests script their own.
public protocol DaemonLink: Sendable {
    var welcome: Welcome { get }
    /// Ends when the connection is lost.
    var events: AsyncStream<SequencedEvent> { get }
    func request(_ request: Request) async throws -> Response
    func close() async
    /// Whether the connection still answers (#842): pings the peer and waits a few seconds for any sign of life. False
    /// means it is silently dead (and the transport underneath has ended). Links that can't tell say true.
    func checkAlive() async -> Bool
    /// Host notifications (`DaemonClient.follow(notifications:)`): stream registered before the subscribe, ends with the link.
    func follow(notifications params: NotificationsSubscribeParams) async throws -> AsyncStream<HostNotification>
    /// A new filter for the live subscription (`DaemonClient.updateNotifications`).
    func updateNotifications(_ params: NotificationsSubscribeParams) async throws
}

extension DaemonLink {
    public func checkAlive() async -> Bool { true }

    /// Links that carry no notifications (test fakes) refuse; the store logs it and carries on.
    public func follow(notifications params: NotificationsSubscribeParams) async throws -> AsyncStream<HostNotification> {
        throw ClientError.unexpectedResponse
    }

    public func updateNotifications(_ params: NotificationsSubscribeParams) async throws {
        throw ClientError.unexpectedResponse
    }
}

/// Opens a connection and completes the handshake. A `ProtocolError` with code `versionMismatch` means the daemon is
/// the wrong version.
public protocol DaemonConnecting: Sendable {
    func connect() async throws -> any DaemonLink
    /// `connect()` whose hello asks a daemon of another protocol version to restart once its agents are idle
    /// (`Hello.restartWhenIdle`, #494). Only the local socket can ask; the default ignores the flag.
    func connect(restartWhenIdle: Bool) async throws -> any DaemonLink
}

extension DaemonConnecting {
    public func connect(restartWhenIdle: Bool) async throws -> any DaemonLink { try await connect() }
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
    public func checkAlive() async -> Bool { await client.checkAlive() }

    public func follow(notifications params: NotificationsSubscribeParams) async throws -> AsyncStream<HostNotification> {
        try await client.follow(notifications: params)
    }

    public func updateNotifications(_ params: NotificationsSubscribeParams) async throws {
        try await client.updateNotifications(params)
    }
}

#if os(macOS)
/// Connects to the daemon's Unix socket (the Debug or Release one, by `PercolatorHome`). macOS only: iOS has no local
/// daemon (ADR 0002).
public struct SocketConnector: DaemonConnecting {
    public let socket: URL
    public let clientKind: ClientKind
    /// A `.tool` client's session token (#258); nil for every other client.
    public let token: String?
    /// Fetches a fresh person ticket (ADR 0005) for the connection's nonce (#515, ADR 0007) on every connect, reconnects
    /// included (a ticket is single use and bound to one connection); nil from it connects unverified. Only the app and
    /// its menu bar helper pass one. Called once the socket is connected and its nonce arrived, never before: the XPC
    /// rendezvous is a launchd MachService, so a message to it would launch a daemon the person stopped.
    public let personTicket: (@Sendable (_ nonce: String) async -> String?)?
    /// Times `nonceWait`.
    public let clock: any Clock<Duration>

    /// How long a person connect waits for the daemon's nonce before saying hello unverified (an older daemon sends
    /// none; it answers that hello with `versionMismatch`).
    public static let nonceWait: Duration = .seconds(3)

    public init(
        socket: URL = PercolatorHome.socket(), clientKind: ClientKind = .mac, token: String? = nil,
        personTicket: (@Sendable (_ nonce: String) async -> String?)? = nil, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.socket = socket
        self.clientKind = clientKind
        self.token = token
        self.personTicket = personTicket
        self.clock = clock
    }

    /// A socket path too long to dial throws `SocketPathTooLongError` (permanent); every other failure as thrown.
    public func connect() async throws -> any DaemonLink { try await connect(restartWhenIdle: false) }

    /// Kept in the system log (#561): why a person connect ended unverified.
    static let logger = Logger(subsystem: "dev.percolator.client", category: "person")

    /// A person connect the daemon welcomes as unverified (`Welcome.unverified`, #561: no ticket in time, or one refused)
    /// is closed and made once more with a fresh ticket; the second answer stands either way.
    public func connect(restartWhenIdle: Bool) async throws -> any DaemonLink {
        let first = try await connectOnce(restartWhenIdle: restartWhenIdle)
        guard personTicket != nil, first.welcome.unverified == true else { return first }
        Self.logger.notice("the daemon welcomed this connection as unverified; connecting once more with a fresh ticket")
        await first.close()
        let second = try await connectOnce(restartWhenIdle: restartWhenIdle)
        if second.welcome.unverified == true {
            Self.logger.error("the daemon welcomed this connection as unverified again: person-only answers will be refused")
        }
        return second
    }

    private func connectOnce(restartWhenIdle: Bool) async throws -> any DaemonLink {
        do {
            let connection = try await FramedConnection.connect(unixPath: socket.path)
            var source: (@Sendable (DaemonClient) async -> String?)?
            if let fetch = personTicket {
                let clock = clock
                source = { @Sendable (client: DaemonClient) async -> String? in
                    guard let nonce = await client.connectionNonce(within: Self.nonceWait, clock: clock) else {
                        Self.logger.notice("no nonce from the daemon within \(String(describing: Self.nonceWait), privacy: .public): saying hello without a person ticket")
                        return nil
                    }
                    let ticket = await fetch(nonce)
                    if ticket == nil { Self.logger.notice("the person rendezvous gave no ticket: saying hello without one") }
                    return ticket
                }
            }
            let (client, welcome) = try await DaemonClient.connect(
                transport: connection, clientKind: clientKind, token: token, restartWhenIdle: restartWhenIdle, ticketSource: source
            )
            return DaemonClientLink(client: client, welcome: welcome)
        } catch FramedConnectionError.socketPathTooLong(let path, let bytes, let limit) {
            throw SocketPathTooLongError(path: path, bytes: bytes, limit: limit)
        }
    }
}
#endif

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
