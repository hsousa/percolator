import Foundation
@testable import PercolatorProtocol

/// Version 171's message field pins (#1174): 170's plus editor selections.
extension WireSurfaceTests {
    static let messageFieldSurfaces171: [String: [String]] = messageFieldSurfaces170.merging([
        "EditorSelectParams": ["bufferID", "epoch", "length", "location", "revision", "sessionID"],
        "EditorSelectionInfo": ["current", "length", "location", "path", "range", "revision", "text", "truncated"],
        "EditorSelections": ["selections"],
        "EditorLineRange": ["column", "endColumn", "endLine", "line"],
        "LayoutRevealParams": ["selection", "sessionID", "surface"],
    ]) { _, added in added }

    /// The keys of 171's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields171() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let range = EditorLineRange(line: 1, column: 2, endLine: 3, endColumn: 4)
        let info = EditorSelectionInfo(
            path: "a.swift", revision: 1, location: 0, length: 1, range: range, text: "t", truncated: true, current: true
        )
        return try [
            "EditorSelectParams": keys(
                EditorSelectParams(sessionID: session, bufferID: "b", epoch: "e", revision: 1, location: 0, length: 1)
            ),
            "EditorSelectionInfo": keys(info),
            "EditorSelections": keys(EditorSelections(selections: [info])),
            "EditorLineRange": keys(range),
            "LayoutRevealParams": keys(LayoutRevealParams(sessionID: session, surface: .settings, selection: range)),
        ]
    }
}
