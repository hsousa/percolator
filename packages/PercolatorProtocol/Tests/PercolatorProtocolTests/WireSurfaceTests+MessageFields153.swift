import Foundation
@testable import PercolatorProtocol

/// Version 153's message field pins (#1067): 152's plus the VM image setup per Xcode.
extension WireSurfaceTests {
    static let messageFieldSurfaces153: [String: [String]] = messageFieldSurfaces152.merging([
        "VMImageProgress": ["percent", "step", "xcode"],
        "VMImageState": ["currentBuild", "failure", "images", "screenRunAt", "setup", "sourceNeeded", "tart"],
        "VMImageSetupParams": ["source", "update", "xcode"],
        "VMImageSourceNeeded": ["repository", "tag", "tags", "xcode", "xcodeBuild", "xcodeVersion"],
    ]) { _, added in added }

    /// The keys of 153's new and grown types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields153() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let needed = VMImageSourceNeeded(xcode: "27D5", xcodeVersion: "27.3", xcodeBuild: "27D5", tag: "27.3", repository: "r", tags: [])
        var state = VMImageWireTests.state
        state.sourceNeeded = needed
        return [
            "VMImageProgress": try keys(VMImageProgress(step: "s", percent: 1, xcode: "27D5")),
            "VMImageState": try keys(state),
            "VMImageSetupParams": try keys(VMImageSetupParams(xcode: "27.2", source: "r:27", update: true)),
            "VMImageSourceNeeded": try keys(needed),
        ]
    }
}
