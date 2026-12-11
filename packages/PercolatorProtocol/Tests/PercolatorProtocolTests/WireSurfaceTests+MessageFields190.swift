import Foundation
@testable import PercolatorProtocol

/// Version 190's message field pins (#1368): 189's plus `SimulatorUIElement.identifier`.
extension WireSurfaceTests {
    static let messageFieldSurfaces190: [String: [String]] = messageFieldSurfaces189.merging([
        "SimulatorUIElement": ["enabled", "h", "identifier", "label", "role", "value", "w", "x", "y"],
    ]) { _, added in added }

    /// The keys of 190's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields190() throws -> [String: [String]] {
        let element = SimulatorUIElement(role: "r", label: "l", value: "v", identifier: "i", x: 0, y: 0, w: 1, h: 1, enabled: true)
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(element)) as? [String: Any])?.keys.sorted() ?? []
        return ["SimulatorUIElement": keys]
    }
}
