import Foundation
@testable import PercolatorProtocol

/// Version 175's message field pins (#1268): 174's plus `SessionArchiveParams.children|forceChildren`,
/// `ProtocolError.children` and `ArchiveChild`.
extension WireSurfaceTests {
    static let messageFieldSurfaces175: [String: [String]] = messageFieldSurfaces174.merging([
        "SessionArchiveParams": ["children", "force", "forceChildren", "ifIdle", "removeWorktree", "sessionID", "stopWork"],
        "ProtocolError": ["children", "code", "message", "mismatch"],
        "ArchiveChild": ["losses", "name", "sessionID"],
    ]) { _, added in added }

    /// The keys of 175's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields175() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let child = ArchiveChild(sessionID: session, name: "c", losses: [.uncommitted])
        let params = SessionArchiveParams(
            sessionID: session, removeWorktree: false, force: false, ifIdle: true, stopWork: true, children: .archive, forceChildren: true
        )
        let error = ProtocolError(
            code: .childrenWouldLoseWork, message: "m", mismatch: VersionMismatch(daemonVersion: "1", protocolVersion: 175), children: [child]
        )
        return try ["SessionArchiveParams": keys(params), "ProtocolError": keys(error), "ArchiveChild": keys(child)]
    }
}
