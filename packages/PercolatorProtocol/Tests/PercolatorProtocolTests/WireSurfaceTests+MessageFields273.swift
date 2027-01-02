import Foundation
@testable import PercolatorProtocol

/// Version 273's message field pins (#1734): 272's plus what cleanup rules skip.
extension WireSurfaceTests {
    static let messageFieldSurfaces273: [String: [String]] = messageFieldSurfaces272.merging([
        "DiskSkippedParams": ["projectID"],
        "DiskSkipped": ["paths", "total"],
    ]) { $1 }

    /// The keys of 273's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields273() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "DiskSkippedParams": try keys(DiskSkippedParams(projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"))),
            "DiskSkipped": try keys(DiskSkipped(paths: ["a"])),
        ]
    }
}
