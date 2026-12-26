import Foundation
@testable import PercolatorProtocol

/// Version 108's message field pins (#812): 107's plus `AgentNotice.toolUseID`.
extension WireSurfaceTests {
    static let messageFieldSurfaces108: [String: [String]] = messageFieldSurfaces107.merging([
        "AgentNotice": ["id", "level", "sentAt", "text", "toolUseID"],
    ]) { _, added in added }

    /// The keys of 108's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields108() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let notice = AgentNotice(id: "n", level: .warning, text: "t", sentAt: Date(timeIntervalSince1970: 0.25), toolUseID: "toolu_1", landing: MergeQueueWireTests.summary)
        return try ["AgentNotice": keys(notice)]
    }
}
