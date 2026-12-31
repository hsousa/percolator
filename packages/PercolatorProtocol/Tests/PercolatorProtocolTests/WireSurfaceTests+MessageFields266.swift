import Foundation
@testable import PercolatorProtocol

/// Version 266's message field pins (#1704): 265's plus `ToolResult.leftOut`.
extension WireSurfaceTests {
    static let messageFieldSurfaces266: [String: [String]] = messageFieldSurfaces265.merging([
        "ToolResult": ["content", "images", "isError", "leftOut", "omittedBytes", "questionAnswers", "toolUseID", "truncated"],
        "AgentToolResultsParams": ["agentID", "toolUseIDs"],
        "AgentToolResults": ["remaining", "results"],
    ]) { $1 }

    /// The keys of 266's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields266() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let image = ToolResultImage(mimeType: "image/jpeg", data: Data([1]), width: 1, height: 1)
        var result = ToolResult(
            toolUseID: "t", content: "", isError: false, truncated: true, images: [image],
            questionAnswers: [QuestionAnswer(question: "q", answer: "a")], omittedBytes: 9
        )
        result.leftOut = true
        let params = AgentToolResultsParams(agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), toolUseIDs: ["t"])
        return [
            "ToolResult": try keys(result), "AgentToolResultsParams": try keys(params),
            "AgentToolResults": try keys(AgentToolResults(results: [result], remaining: ["u"])),
        ]
    }
}
