import Foundation
@testable import PercolatorProtocol

/// Version 267's message field pins (#1711): 266's plus the `swipe` viewer kind.
extension WireSurfaceTests {
    static let messageFieldSurfaces267: [String: [String]] = messageFieldSurfaces266.merging([
        "BrowserViewerEvent.swipe": ["kind", "sessionID", "swipe", "tabID"],
        "BrowserSwipe": ["direction", "progress"],
    ]) { $1 }

    /// The keys of 267's new kind (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields267() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = HostID(rawValue: "h")
        let swipe = BrowserSwipe(direction: .back, progress: 0.5)
        return try [
            "BrowserViewerEvent.swipe": keys(BrowserViewerEvent(
                sessionID: SessionID(host: host, local: "s"), tabID: BrowserTabID(host: host, local: "b"), kind: .swipe(swipe))),
            "BrowserSwipe": keys(swipe),
        ]
    }
}
