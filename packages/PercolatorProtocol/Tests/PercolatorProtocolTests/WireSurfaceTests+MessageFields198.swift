import Foundation
@testable import PercolatorProtocol

/// Version 198's message field pins (#1386): 197's plus `TerminalSubscription` (first pinned here) with `snapshot`.
extension WireSurfaceTests {
    static let messageFieldSurfaces198: [String: [String]] = messageFieldSurfaces197.merging([
        "TerminalSubscription": ["cols", "info", "replayEnd", "replayStart", "rows", "snapshot", "streamID", "terminalID"],
    ]) { _, added in added }

    /// The keys of 198's new or changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields198() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let subscription = TerminalSubscription(
            terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24,
            info: info, snapshot: true
        )
        return ["TerminalSubscription": try keys(subscription)]
    }
}
