import Foundation
@testable import PercolatorProtocol

/// Version 159's message field pins (#1120): 158's plus `SessionReportParams` (`confirm` added).
extension WireSurfaceTests {
    static let messageFieldSurfaces159: [String: [String]] = messageFieldSurfaces158.merging([
        "SessionReportParams": ["confirm", "sessionID", "state", "summary"],
    ]) { _, added in added }

    /// The keys of 159's pinned types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields159() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        return [
            "SessionReportParams": try keys(SessionReportParams(sessionID: session, state: .handoff, summary: "s", confirm: true)),
        ]
    }
}
