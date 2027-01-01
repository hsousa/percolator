import Foundation
@testable import PercolatorProtocol

/// Version 270's message field pins (#1730): 269's plus a project's cleanup rules.
extension WireSurfaceTests {
    static let messageFieldSurfaces270: [String: [String]] = messageFieldSurfaces269.merging([
        "DisposableRule": ["glob", "keep", "olderThanDays"],
    ]) { $1 }

    /// The keys of 270's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields270() throws -> [String: [String]] {
        var rule = DisposableRule(glob: "a/*", keep: 1, olderThanDays: 2)
        rule.builtIn = true
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(rule)) as? [String: Any]
        return ["DisposableRule": object?.keys.sorted() ?? []]
    }
}
