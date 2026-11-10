import Foundation
@testable import PercolatorProtocol

/// Version 80's message field pins (#398): 79's plus `BrowserTab.favicon`.
extension WireSurfaceTests {
    static let messageFieldSurfaces80: [String: [String]] = messageFieldSurfaces79
        .merging([
            "BrowserTab": ["agentActive", "appearance", "canGoBack", "canGoForward", "contextID", "favicon", "id", "loading", "title", "url", "viewport"],
        ]) { _, added in added }

    /// The keys of 80's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields80() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserTab": keys(BrowserTab(id: Self.browserTab, url: "u", title: "t", loading: true, canGoBack: true, canGoForward: false,
                                          contextID: 1, viewport: BrowserViewport(w: 1, h: 2, scale: 2), agentActive: true, appearance: .dark,
                                          favicon: BrowserFaviconWireTests.png)),
        ]
    }
}
