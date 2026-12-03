import Foundation
@testable import PercolatorProtocol

/// Version 170's message field pins (#1175): 169's plus `editor.saveCopy`.
extension WireSurfaceTests {
    static let messageFieldSurfaces170: [String: [String]] = messageFieldSurfaces169.merging([
        "EditorSaveCopyParams": ["bufferID", "path", "replace", "sessionID"],
    ]) { _, added in added }

    /// The keys of 170's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields170() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        return try [
            "EditorSaveCopyParams": keys(EditorSaveCopyParams(sessionID: session, bufferID: "b", path: "copy.txt", replace: true)),
        ]
    }
}
