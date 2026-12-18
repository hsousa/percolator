import Foundation
@testable import PercolatorProtocol

/// Version 212's message field pins: 211's plus `PanelInfo.props` (#1428).
extension WireSurfaceTests {
    static let messageFieldSurfaces212: [String: [String]] = messageFieldSurfaces211.merging([
        "PanelInfo": ["error", "folder", "name", "needsApproval", "props", "source", "symbol", "title"],
    ]) { _, added in added }

    /// The keys of 212's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields212() throws -> [String: [String]] {
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .project, folder: "/f", error: "e", needsApproval: true, props: ["issue": .number(1)])
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(info)) as? [String: Any])?.keys.sorted() ?? []
        return ["PanelInfo": keys]
    }
}
