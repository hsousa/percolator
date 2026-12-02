import Foundation
@testable import PercolatorProtocol

/// Version 169's message field pins (#1204): 167's plus save outcomes.
extension WireSurfaceTests {
    static let messageFieldSurfaces169: [String: [String]] = messageFieldSurfaces167.merging([
        "EditorBuffer": ["author", "bom", "bufferID", "epoch", "lineEnding", "revision", "saveFailure", "savedRevision", "text"],
        "EditorSaved": ["bufferID", "epoch", "failure", "revision", "sessionID"],
    ]) { _, added in added }

    /// The keys of 169's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields169() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        let buffer = EditorBuffer(
            bufferID: "b", epoch: "e", revision: 1, text: "t", author: TextAuthor("c1"), lineEnding: .crlf, bom: true, savedRevision: 0,
            saveFailure: "the disk is full"
        )
        return try [
            "EditorBuffer": keys(buffer),
            "EditorSaved": keys(EditorSaved(sessionID: session, bufferID: "b", epoch: "e", revision: 1, failure: "the disk is full")),
        ]
    }
}
