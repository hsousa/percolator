import Foundation
@testable import PercolatorProtocol

/// Version 79's message field pins (#320): 78's minus the port tunnel types and `BrowserUpdateParams`, plus
/// `BrowserTab.appearance` and `BrowserSetAppearanceParams`.
extension WireSurfaceTests {
    static let removedIn79: Set<String> = ["PortOpenParams", "PortOpened", "PortCloseParams", "PortClosed", "BrowserUpdateParams"]

    static let messageFieldSurfaces79: [String: [String]] = messageFieldSurfaces78
        .filter { !removedIn79.contains($0.key) }
        .merging([
            "BrowserTab": ["agentActive", "appearance", "canGoBack", "canGoForward", "contextID", "id", "loading", "title", "url", "viewport"],
            "BrowserSetAppearanceParams": ["appearance", "tabID"],
        ]) { _, added in added }

    /// The keys of 79's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields79() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserTab": keys(BrowserTab(id: Self.browserTab, url: "u", title: "t", loading: true, canGoBack: true, canGoForward: false,
                                          contextID: 1, viewport: BrowserViewport(w: 1, h: 2, scale: 2), agentActive: true, appearance: .dark)),
            "BrowserSetAppearanceParams": keys(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: .dark)),
        ]
    }
}
