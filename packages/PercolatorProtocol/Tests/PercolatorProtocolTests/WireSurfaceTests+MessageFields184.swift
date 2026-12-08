import Foundation
@testable import PercolatorProtocol

/// Version 184's message field pins (#1312): 183's plus a frame's own corner radii.
extension WireSurfaceTests {
    static let messageFieldSurfaces184: [String: [String]] = messageFieldSurfaces183.merging([
        "SimulatorFrame": ["id", "imageHeight", "imageWidth", "screen", "screenCornerRadii", "screenCornerRadius", "screenRect"],
        "SimulatorCornerRadii": ["bottomLeft", "bottomRight", "topLeft", "topRight"],
    ]) { _, added in added }

    /// The keys of 184's new type (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields184() throws -> [String: [String]] {
        let radii = SimulatorCornerRadii(topLeft: 8, topRight: 59, bottomLeft: 8, bottomRight: 59)
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(radii)) as? [String: Any]
        return ["SimulatorCornerRadii": object?.keys.sorted() ?? []]
    }
}
