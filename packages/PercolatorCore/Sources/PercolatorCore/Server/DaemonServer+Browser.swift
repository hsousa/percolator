import Foundation
import PercolatorProtocol

/// What a `browser.*` request names (#319): its session, or a tab whose owning session the store resolves.
enum BrowserTarget: Equatable, Sendable {
    case session(SessionID)
    case tab(BrowserTabID)
}

extension Request {
    /// Non-nil for every `browser.*` request (`ToolScopeRoutingTests.everyBrowserRequestNamesItsTarget`), nil otherwise.
    var browserTarget: BrowserTarget? {
        switch self {
        case .browserOpen(let params): .session(params.sessionID)
        case .browserUpdate(let params): .tab(params.tabID)
        case .browserNavigate(let params): .tab(params.tabID)
        case .browserBack(let target), .browserForward(let target), .browserReload(let target), .browserControl(let target):
            .tab(target.tabID)
        case .browserGeometry(let params): .tab(params.tabID)
        case .browserInput(let params): .tab(params.tabID)
        case .browserZoom(let params): .tab(params.tabID)
        default: nil
        }
    }
}

extension DaemonServer {
    /// Why a `browser.*` request is refused before it runs, or nil. Fails closed: one naming no target is
    /// `invalidRequest` for every connection. A remote connection needs the topic of the session it names, or of the
    /// session holding its tab (unknown tab `notFound`; no resolver `invalidRequest`).
    static func browserRefusal(
        _ request: Request, sessions: (any SessionResolving)?, kind: ConnectionKind, topics: Set<SessionID>
    ) async -> ProtocolError? {
        guard let target = request.browserTarget else {
            return ProtocolError(code: .invalidRequest, message: "browser request without a session or tab")
        }
        guard kind.isRemote else { return nil }
        guard let sessions else {
            return ProtocolError(code: .invalidRequest, message: "Browser requests need a session topic (session:<id>), which this daemon can't resolve")
        }
        let owner: SessionID
        switch target {
        case .session(let id):
            owner = id
        case .tab(let tab):
            guard let found = await sessions.sessionID(forBrowserTab: tab) else {
                return ProtocolError(code: .notFound, message: "No such browser tab \(tab)")
            }
            owner = found
        }
        return topics.contains(owner) ? nil : notSubscribed(owner)
    }
}
