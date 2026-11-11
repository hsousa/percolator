import Foundation
@testable import PercolatorProtocol

/// Version 86's message field pins (#474): 85's plus `files.readRange` (`FileRangeParams`, `FileChunk`) and the `file`
/// envelope (`FileChanged`).
extension WireSurfaceTests {
    static let messageFieldSurfaces86: [String: [String]] = messageFieldSurfaces85.merging([
        "FileRangeParams": ["length", "offset", "path", "sessionID"],
        "FileChunk": ["data", "total", "version"],
        "FileChanged": ["change", "path", "sessionID"],
    ]) { _, added in added }

    /// The keys of 86's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields86() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "FileRangeParams": keys(FileRangeParams(sessionID: Self.session.id, path: "a", offset: 0, length: 1)),
            "FileChunk": keys(FileChunk(data: Data([1]), total: 1, version: "v")),
            "FileChanged": keys(FileChanged(sessionID: Self.session.id, path: "a", change: .deleted)),
        ]
    }
}
