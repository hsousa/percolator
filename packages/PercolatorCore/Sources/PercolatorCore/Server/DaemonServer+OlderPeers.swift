import PercolatorProtocol

/// A request from a peer older than this daemon, read as that peer meant it (ADR 0036 window).
extension DaemonServer {
    /// The protocol that added `SessionArchiveParams.children` (#1268).
    static let archiveChildrenSince = 175

    /// `request` as sent by a peer speaking `peerVersion`: a `session.archive` from before `archiveChildrenSince` omits
    /// `children` because it can't ask, so it keeps them (the behaviour it was built for) instead of being refused
    /// `hasChildren`.
    static func asMeant(_ request: Request, peerVersion: Int) -> Request {
        guard case var .sessionArchive(params) = request, peerVersion < archiveChildrenSince, params.children == nil else { return request }
        params.children = .keep
        return .sessionArchive(params)
    }
}
