import Foundation
import PercolatorClient
import PercolatorProtocol

/// The real `ToolContext`: a `.tool` connection to percolatord, scoped by its token to one session. Connects on first
/// use; a request whose connection dropped reconnects once and is sent again. Every failure is a `ToolError` worded
/// for the agent ("daemon unreachable", "token rejected", or the daemon's own refusal); the process carries on and the
/// next call tries again.
///
/// The session's tabs come from the scoped welcome (its own session only) and its `session.upserted` events.
public actor DaemonSession: ToolContext {
    typealias Connector = @Sendable () async throws -> (DaemonClient, Welcome)

    private let connector: Connector
    private let sessionID: SessionID
    private let tabWait: Duration
    private var client: DaemonClient?
    private var connecting: Task<DaemonClient, any Error>?
    private var eventsTask: Task<Void, Never>?
    private var tabs: [BrowserTab] = []

    /// `tabWait`: how long `openBrowser` waits for the opened tab to arrive in a `session.upserted` before answering
    /// with what it asked for.
    public init(socket: URL, token: String, sessionID: SessionID, tabWait: Duration = .seconds(2)) {
        self.init(sessionID: sessionID, tabWait: tabWait) { try await Self.connect(socket: socket, token: token) }
    }

    /// Tests: `connector` makes each connection (a fault-injecting transport, say).
    init(sessionID: SessionID, tabWait: Duration = .seconds(2), connector: @escaping Connector) {
        self.connector = connector
        self.sessionID = sessionID
        self.tabWait = tabWait
    }

    public func openBrowser(url: String, region: LayoutRegion?) async throws -> BrowserTab {
        let response = try await send(.browserOpen(BrowserOpenParams(sessionID: sessionID, url: url, region: region)))
        guard case .browserTab(let id) = response else { throw Self.unexpected(response) }
        let deadline = ContinuousClock.now + tabWait
        while ContinuousClock.now < deadline {
            if let tab = tabs.first(where: { $0.id == id }) { return tab }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return tabs.first { $0.id == id } ?? BrowserTab(id: id, url: url)
    }

    public func browserTabs() async throws -> [BrowserTab] {
        _ = try await connected()
        return tabs
    }

    public func closeBrowser(tab: BrowserTabID) async throws {
        // A resend after a lost answer finds the tab already closed: the daemon refuses it as unknown, which is success.
        _ = try await send(.layoutApply(LayoutApplyParams(sessionID: sessionID, op: .closeTab(.browser(tab))))) {
            !$0.tabs.contains { $0.id == tab }
        }
        tabs.removeAll { $0.id == tab }
    }

    /// Sends `request`, reconnecting once if the connection turns out to be gone. A daemon refusal throws its message.
    /// `acceptsRefusalAfterRetry`: asked when the resend is refused; true turns the refusal into success (idempotent ops).
    private func send(_ request: Request, acceptsRefusalAfterRetry: ((isolated DaemonSession) -> Bool)? = nil) async throws -> Response {
        var retried = false
        while true {
            let client = try await connected()
            let response: Response
            do {
                response = try await client.request(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                drop(client)
                if retried { throw ToolError("Percolator daemon unreachable: the connection was lost (\(error))") }
                retried = true
                continue
            }
            if case .failure(let refusal) = response {
                if retried, acceptsRefusalAfterRetry?(self) == true { return response }
                throw ToolError(refusal.message)
            }
            return response
        }
    }

    /// The open connection, or a new one (one connect at a time, shared by concurrent callers).
    private func connected() async throws -> DaemonClient {
        if let current = client {
            if await !current.isClosed { return current }
            drop(current)
        }
        if let connecting { return try await connecting.value }
        let task = Task { [connector] in
            defer { connecting = nil }
            let (client, welcome) = try await connector()
            adopt(client, welcome: welcome)
            return client
        }
        connecting = task
        return try await task.value
    }

    private static func connect(socket: URL, token: String) async throws -> (DaemonClient, Welcome) {
        do {
            return try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
        } catch let error as ProtocolError where error.code == .versionMismatch {
            throw ToolError("Percolator daemon version mismatch: \(error.message). Restart the agent after updating Percolator.")
        } catch let error as ProtocolError {
            throw ToolError("Percolator token rejected: \(error.message)")
        } catch {
            throw ToolError("Percolator daemon unreachable at \(socket.path): \(error)")
        }
    }

    private func adopt(_ client: DaemonClient, welcome: Welcome) {
        self.client = client
        tabs = welcome.snapshot.sessions.first { $0.id == sessionID }?.browserTabs ?? []
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            for await sequenced in client.events {
                guard case .sessionUpserted(let session) = sequenced.event else { continue }
                await self?.apply(session, from: client)
            }
        }
    }

    private func apply(_ session: Session, from source: DaemonClient) {
        guard source === client, session.id == sessionID else { return }
        tabs = session.browserTabs ?? []
    }

    private func drop(_ dropped: DaemonClient) {
        guard dropped === client else { return }
        client = nil
        eventsTask?.cancel()
        eventsTask = nil
        Task { await dropped.close() }
    }

    /// Tests: closes the connection as if the daemon had gone away, keeping it as the current one.
    func dropConnection() async {
        await client?.close()
    }

    private static func unexpected(_ response: Response) -> ToolError {
        ToolError("Unexpected answer from the Percolator daemon: \(response)")
    }
}
