import Foundation

/// `agent.toolResults` (266, #1704): results a window or a page left out (`ToolResult.leftOut`), whole. Answered
/// `.toolResults`.
public struct AgentToolResultsParams: Codable, Hashable, Sendable {
    /// Results looked up per request; ids past it come back in `AgentToolResults.remaining`.
    public static let maxCount = 500

    public var agentID: AgentID
    public var toolUseIDs: [String]

    public init(agentID: AgentID, toolUseIDs: [String]) {
        self.agentID = agentID
        self.toolUseIDs = toolUseIDs
    }
}

/// The results asked for, in the order asked. An id in neither list has no result in the agent's conversation (any more).
public struct AgentToolResults: Codable, Hashable, Sendable {
    public var results: [ToolResult]
    /// Asked for but past the answer's size: ask again for these. At least one id is always answered.
    public var remaining: [String]

    public init(results: [ToolResult], remaining: [String] = []) {
        self.results = results
        self.remaining = remaining
    }

    private enum CodingKeys: String, CodingKey { case results, remaining }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        results = try container.decode([ToolResult].self, forKey: .results)
        remaining = try container.decodeIfPresent([String].self, forKey: .remaining) ?? []
    }
}

extension ToolUse {
    /// The call makes a picture that shows under its turn's answer while the turn is folded: its result is never left out.
    public var generatesImage: Bool { Self.generatesImage(name: name) }
    /// Whatever the spelling: `imageGeneration`, `image_generation`.
    public static func generatesImage(name: String) -> Bool {
        name.lowercased().filter { $0 != "_" && $0 != "-" } == "imagegeneration"
    }
}

extension ToolResult {
    /// Text and picture bytes a result may hold and still always travel whole: a marker would save nothing worth a request.
    public static let alwaysWholeBytes = 1024

    /// The marker sent in this result's place: which call, whether it failed, nothing of what it said.
    public var markedLeftOut: ToolResult {
        var marker = ToolResult(toolUseID: toolUseID, content: "", isError: isError, truncated: false)
        marker.leftOut = true
        return marker
    }

    /// Whether a window may send a marker instead: not a small one, nor an answered question (its row shows the answers).
    public var canBeLeftOut: Bool {
        guard questionAnswers == nil, leftOut != true else { return false }
        return content.utf8.count + (images ?? []).reduce(0) { $0 + $1.data.count } > Self.alwaysWholeBytes
    }
}
