import PercolatorProtocol

/// A request from a peer older than this daemon, read as that peer meant it (ADR 0036 window).
extension DaemonServer {
    /// The protocol that added `SessionArchiveParams.children` (#1268).
    static let archiveChildrenSince = 175

    /// `request` as sent by a peer speaking `peerVersion`: a `session.archive` from before `archiveChildrenSince` omits
    /// `children` because it can't ask, so it keeps them (the behaviour it was built for) instead of being refused
    /// `hasChildren`. An `agent.history` says whether that peer takes markers for larger tool results (#1704).
    static func asMeant(_ request: Request, peerVersion: Int) -> Request {
        if case var .agentHistory(params) = request {
            params.leavesOutResults = peerVersion >= ProtocolVersion.toolResultsOnDemand
            return .agentHistory(params)
        }
        guard case var .sessionArchive(params) = request, peerVersion < archiveChildrenSince, params.children == nil else { return request }
        params.children = .keep
        return .sessionArchive(params)
    }
}
