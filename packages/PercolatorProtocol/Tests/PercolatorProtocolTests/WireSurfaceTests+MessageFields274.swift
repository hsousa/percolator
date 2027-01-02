import Foundation
@testable import PercolatorProtocol

/// Version 274's message field pins (#1729): 273's plus where a project's name and icon come from.
extension WireSurfaceTests {
    static let messageFieldSurfaces274: [String: [String]] = messageFieldSurfaces273.merging([
        "ProjectDetection": ["icon", "name"],
        "DetectedName": ["file", "key", "value"],
        "DetectedIcon": ["kind", "path"],
    ]) { $1 }

    /// The keys of 274's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields274() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let name = DetectedName(value: "n", file: "f", key: "k"), icon = DetectedIcon(path: "p", kind: .web)
        return try ["ProjectDetection": keys(ProjectDetection(name: name, icon: icon)), "DetectedName": keys(name), "DetectedIcon": keys(icon)]
    }
}
