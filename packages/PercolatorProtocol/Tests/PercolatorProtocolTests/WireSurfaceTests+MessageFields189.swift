import Foundation
@testable import PercolatorProtocol

/// Version 189's message field pins (#1366): 188's plus `SessionOutcome.inferred`.
extension WireSurfaceTests {
    static let messageFieldSurfaces189: [String: [String]] = messageFieldSurfaces188.merging([
        "SessionOutcome": ["at", "inferred", "state", "summary"],
    ]) { _, added in added }

    /// The keys of 189's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields189() throws -> [String: [String]] {
        let outcome = SessionOutcome(state: .done, summary: "s", at: Date(timeIntervalSince1970: 0), inferred: true)
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(outcome)) as? [String: Any])?.keys.sorted() ?? []
        return ["SessionOutcome": keys]
    }
}
