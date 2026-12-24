import Foundation
@testable import PercolatorProtocol

/// Version 232's message field pins (#1572): 231's plus the `media` kind of `FileContent`.
extension WireSurfaceTests {
    static let messageFieldSurfaces232: [String: [String]] = messageFieldSurfaces231.merging([
        "FileContent.media": ["kind", "size", "type", "version"],
    ]) { $1 }

    /// The keys of 232's new kind (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields232() throws -> [String: [String]] {
        let data = try PercolatorJSON.encoder().encode(FileContent.media(type: "video/mp4", size: 1, version: "v"))
        return ["FileContent.media": (try JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys.sorted() ?? []]
    }
}
