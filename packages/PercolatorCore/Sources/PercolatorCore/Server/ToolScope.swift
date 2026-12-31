import Foundation
import PercolatorProtocol

/// What a `.tool` connection (the percolator MCP server an agent runs) may touch: one session, on behalf of one agent.
/// Minted with its token by `ToolTokenRegistry`; `DaemonServer` holds it per connection and passes it to
/// `RequestHandling.handle(_:connection:isRemote:scope:)`. Everything not explicitly allowed is denied.
public struct ToolScope: Hashable, Sendable {
    public let sessionID: SessionID
    public let agentID: AgentID

    public init(sessionID: SessionID, agentID: AgentID) {
        self.sessionID = sessionID
        self.agentID = agentID
    }

    /// The welcome snapshot as a scoped connection sees it: its session only (if it still exists); no projects,
    /// accounts, usage, providers, catalogs or host state but the one host setting the tools read (`redacted`).
    func filter(_ snapshot: Snapshot) -> Snapshot {
        Snapshot(
            projects: [], sessions: snapshot.sessions.filter { $0.id == sessionID },
            hostSettings: snapshot.hostSettings.map(Self.redacted))
    }

    /// Host settings as a tool sees them: `xcslotSimIsolation` alone (#1017); every other field is empty.
    static func redacted(_ settings: HostSettings) -> HostSettings {
        HostSettings(
            autoName: HostSettings.AutoName(enabled: false, model: []), xcslotShims: false,
            xcslotSimIsolation: settings.xcslotSimIsolation)
    }

    /// Whether a hub event reaches a scoped connection: its own session's upserts and browser tab states (#319, sent
    /// without `contextID`), and host settings (sent `redacted`, #1017). Default deny, so an event kind added later stays hidden until allowed here.
    func admits(_ event: Event) -> Bool {
        switch event {
        case .sessionUpserted(let session): session.id == sessionID
        case .browserTabState(let state): state.sessionID == sessionID
        case .browserViewer: false // #323: viewer-only, the agent reads pages over cdp
        case .browserAgentPointer: false // #1682: drawn for the person
        case .browserSectionAction: false // #1707: the person's click
        case .browserNotes, .simulatorNotes: false // #1644, #1648: the person's until they send them
        case .layoutRevealed: false // #67: a UI hint for windows; the tool shows nothing
        case .hostSettingsUpdated: true
        default: false
        }
    }

    /// The scope a hello earns: nil for an ordinary client without a token; a `.tool` client's token's scope. Throws (the
    /// handshake is refused) for a `.tool` hello without a valid token, for one over remote access (tool processes run on
    /// this Mac), and for a token sent by any other kind.
    static func forHello(
        _ clientKind: ClientKind, token: String?, connection: ConnectionKind, tokens: ToolTokenRegistry?
    ) async throws -> ToolScope? {
        switch (clientKind, token) {
        case (.tool, let token?):
            guard !connection.isRemote, let scope = await tokens?.scope(for: token) else {
                throw ProtocolError(code: .invalidRequest, message: "This tool's token isn't valid")
            }
            return scope
        case (.tool, nil):
            throw ProtocolError(code: .invalidRequest, message: "A tool must say hello with its token")
        case (_, .some):
            throw ProtocolError(code: .invalidRequest, message: "Only a tool says hello with a token")
        case (_, nil):
            return nil
        }
    }

    /// Sent before a scoped connection whose token was revoked is closed.
    static let revoked = ProtocolError(code: .invalidRequest, message: "This tool's token was revoked")

    /// The answer to a request this scope doesn't allow.
    static func denied(_ request: Request) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(request.method) is not allowed for this tool")
    }
}
