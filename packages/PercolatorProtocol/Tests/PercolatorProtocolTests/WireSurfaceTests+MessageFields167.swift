import Foundation
@testable import PercolatorProtocol

/// Version 167's message field pins (#1168): 166's plus editor buffers.
extension WireSurfaceTests {
    static let messageFieldSurfaces167: [String: [String]] = messageFieldSurfaces166.merging([
        "EditorOpenParams": ["path", "sessionID", "unlock"],
        "EditorOpened": ["buffer", "editable", "reason"],
        "EditorBuffer": ["author", "bom", "bufferID", "epoch", "lineEnding", "revision", "text"],
        "EditorEditParams": ["baseRevision", "bufferID", "epoch", "ops", "sessionID"],
        "EditorEdited": ["revision"],
        "EditorBufferTarget": ["bufferID", "sessionID"],
        "EditorOps": ["author", "bufferID", "epoch", "ops", "revision", "sessionID"],
        "EditorState": ["bufferID", "closed", "editable", "epoch", "reason", "sessionID"],
        "TextOp": ["length", "offset", "text"],
    ]) { _, added in added }

    /// The keys of 167's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields167() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        let buffer = EditorBuffer(bufferID: "b", epoch: "e", revision: 1, text: "t", author: TextAuthor("c1"), lineEnding: .crlf, bom: true)
        let op = TextOp(offset: 0, length: 1, text: "x")
        return try [
            "EditorOpenParams": keys(EditorOpenParams(sessionID: session, path: "a", unlock: true)),
            "EditorOpened": keys(EditorOpened(editable: false, reason: .outsideWorkspace, buffer: buffer)),
            "EditorBuffer": keys(buffer),
            "EditorEditParams": keys(EditorEditParams(sessionID: session, bufferID: "b", epoch: "e", baseRevision: 0, ops: [op])),
            "EditorEdited": keys(EditorEdited(revision: 2)),
            "EditorBufferTarget": keys(EditorBufferTarget(sessionID: session, bufferID: "b")),
            "EditorOps": keys(EditorOps(sessionID: session, bufferID: "b", epoch: "e", revision: 2, ops: [op], author: .disk)),
            "EditorState": keys(EditorState(sessionID: session, bufferID: "b", epoch: "e", editable: false, reason: .deleted, closed: true)),
            "TextOp": keys(op),
        ]
    }
}
