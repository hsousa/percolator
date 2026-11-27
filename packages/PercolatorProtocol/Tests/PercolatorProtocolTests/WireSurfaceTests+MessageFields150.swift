import Foundation
@testable import PercolatorProtocol

/// Version 150's message field pins (#1045): 149's plus the UI-test VM image setup types.
extension WireSurfaceTests {
    static let messageFieldSurfaces150: [String: [String]] = messageFieldSurfaces149.merging([
        "VMImage": ["build", "name", "sizeBytes"],
        "VMImageDeleteParams": ["build"],
        "VMImageProgress": ["percent", "step"],
        "VMImageState": ["currentBuild", "failure", "images", "screenRunAt", "setup", "tart"],
    ]) { _, added in added }

    /// The keys of 150's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields150() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "VMImage": try keys(VMImage(build: "27A1", name: "n", sizeBytes: 1)),
            "VMImageDeleteParams": try keys(VMImageDeleteParams(build: "27A1")),
            "VMImageProgress": try keys(VMImageProgress(step: "s", percent: 1)),
            "VMImageState": try keys(VMImageWireTests.state),
        ]
    }
}
