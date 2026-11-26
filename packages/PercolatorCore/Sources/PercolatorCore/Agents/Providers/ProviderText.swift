import Foundation
import PercolatorProtocol

/// Text helpers shared by every provider adapter.
enum ProviderText {
    /// `text` cut to `ToolResult.maxContentLength` characters, saying how much was cut.
    static func capped(_ text: String) -> String {
        let limit = ToolResult.maxContentLength
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n… [truncated \(text.count - limit) characters]"
    }

    /// THE tool output cut (#868, ADR 0028): past `ToolResult.maxContentLength` characters, the first and last half of it
    /// around a line naming the omitted UTF-8 bytes (also returned). Wire and conversation store hold the same text.
    static func toolOutput(_ text: String) -> (text: String, omittedBytes: Int?) {
        let half = ToolResult.maxContentLength / 2
        guard text.count > 2 * half else { return (text, nil) }
        let head = text.prefix(half)
        let tail = text.suffix(half)
        let omitted = text.utf8.count - head.utf8.count - tail.utf8.count
        return (head + "\n… [\(omitted) bytes omitted] …\n" + tail, omitted)
    }

    /// A tool result whose `content` went through `toolOutput`.
    static func toolResult(
        toolUseID: String, content: String, isError: Bool, images: [ToolResultImage]? = nil, questionAnswers: [QuestionAnswer]? = nil
    ) -> ToolResult {
        let cut = toolOutput(content)
        return ToolResult(
            toolUseID: toolUseID, content: cut.text, isError: isError, truncated: cut.omittedBytes != nil, images: images,
            questionAnswers: questionAnswers, omittedBytes: cut.omittedBytes
        )
    }
}
