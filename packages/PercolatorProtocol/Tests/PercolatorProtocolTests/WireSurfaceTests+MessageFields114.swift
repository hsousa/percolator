import Foundation
@testable import PercolatorProtocol

/// Version 114's message field pins (#836): 113's plus `SessionArchiveParams.ifIdle|stopWork`.
extension WireSurfaceTests {
    static let messageFieldSurfaces114: [String: [String]] = messageFieldSurfaces113.merging([
        "SessionArchiveParams": ["force", "ifIdle", "removeWorktree", "sessionID", "stopWork"],
    ]) { _, added in added }

    /// The keys of 114's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields114() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let params = SessionArchiveParams(
            sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), removeWorktree: false, force: false, ifIdle: true, stopWork: true
        )
        return try ["SessionArchiveParams": keys(params)]
    }
}
