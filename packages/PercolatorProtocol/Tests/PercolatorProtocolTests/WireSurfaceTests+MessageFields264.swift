import Foundation
@testable import PercolatorProtocol

/// Version 264's message field pins (#1695): 263's plus the tab a panel click opened.
extension WireSurfaceTests {
    static let messageFieldSurfaces264: [String: [String]] = messageFieldSurfaces263.merging([
        "PanelActed": ["effect", "openedTab"],
    ]) { $1 }

    /// The keys of 264's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields264() throws -> [String: [String]] {
        let acted = PanelActed(effect: .copy("x"), openedTab: .browser(browserTab))
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(acted)) as? [String: Any]
        return ["PanelActed": object?.keys.sorted() ?? []]
    }
}
