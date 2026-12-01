import Foundation
@testable import PercolatorProtocol

/// Version 165's message field pins (#1153): 164's plus the `diff.blob` types.
extension WireSurfaceTests {
    static let messageFieldSurfaces165: [String: [String]] = messageFieldSurfaces164.merging([
        "DiffBlobParams": ["path", "sessionID", "side", "sizeOnly"],
        "DiffBlob": ["data", "path", "sessionID", "side", "size"],
    ]) { _, added in added }

    /// The keys of 165's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields165() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        return try [
            "DiffBlobParams": keys(DiffBlobParams(sessionID: session, path: "a", side: .base, sizeOnly: true)),
            "DiffBlob": keys(DiffBlob(sessionID: session, path: "a", side: .current, size: 1, data: Data([1]))),
        ]
    }
}
