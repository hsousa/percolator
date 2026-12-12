import Foundation
@testable import PercolatorProtocol

/// Version 192's message field pins (#1371): 191's (= 190's) plus a frame's pressable buttons.
extension WireSurfaceTests {
    static let messageFieldSurfaces192: [String: [String]] = messageFieldSurfaces190.merging([
        "SimulatorFrame": ["buttons", "id", "imageHeight", "imageWidth", "screen", "screenCornerRadii", "screenCornerRadius", "screenRect"],
        "SimulatorFrameButton": ["button", "rect"],
    ]) { _, added in added }

    /// The keys of 192's changed and new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields192() throws -> [String: [String]] {
        let button = SimulatorFrameButton(button: .volumeUp, rect: SimulatorFrameRect(x: 0, y: 100, width: 5, height: 40))
        var frame = simulatorFrame
        frame.buttons = [button]
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return ["SimulatorFrame": try keys(frame), "SimulatorFrameButton": try keys(button)]
    }
}
