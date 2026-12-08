import Foundation
@testable import PercolatorProtocol

/// Version 183's message field pins (#1308): 182's plus the still's answer.
extension WireSurfaceTests {
    static let messageFieldSurfaces183: [String: [String]] = messageFieldSurfaces182.merging([
        "SlotSimulatorScreenshot": ["foregroundBundleID", "jpeg"],
    ]) { _, added in added }

    /// The keys of 183's new type, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields183() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try ["SlotSimulatorScreenshot": keys(SlotSimulatorScreenshot(jpeg: Data([1]), foregroundBundleID: "a.b"))]
    }
}
