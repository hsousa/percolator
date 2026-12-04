import Foundation
@testable import PercolatorProtocol

/// Version 172's message field pins (#1248): 171's plus the drain's hold flag on both sides.
extension WireSurfaceTests {
    static let messageFieldSurfaces172: [String: [String]] = messageFieldSurfaces171.merging([
        "DaemonShutdownParams": ["holdNewWork", "restart", "whenIdle"],
        "DaemonDrain": ["action", "blockerCount", "blockers", "holdsNewWork"],
    ]) { _, added in added }

    /// The keys of 172's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields172() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "DaemonShutdownParams": keys(DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: false)),
            "DaemonDrain": keys(DaemonDrain(action: .restart, blockers: [], holdsNewWork: false)),
        ]
    }
}
