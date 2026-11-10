import Foundation
@testable import PercolatorProtocol

/// Version 83's message field pins (#407): 82's plus `QuestionOption.preview`, `QuestionAnswer` and
/// `ToolResult.questionAnswers`. The `PermissionDecision.answers` case is pinned in `QuestionAnswerWireTests`.
extension WireSurfaceTests {
    static let messageFieldSurfaces83: [String: [String]] = messageFieldSurfaces82.merging([
        "QuestionOption": ["description", "label", "preview"],
        "QuestionAnswer": ["answer", "notes", "preview", "question"],
        "ToolResult": ["content", "images", "isError", "questionAnswers", "toolUseID", "truncated"],
    ]) { _, added in added }

    /// The keys of 83's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields83() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let answer = QuestionAnswer(question: "q", answer: "a", notes: "n", preview: "p")
        let image = ToolResultImage(mimeType: "image/jpeg", data: Data([1]), width: 1, height: 1)
        return try [
            "QuestionOption": keys(QuestionOption(label: "l", description: "d", preview: "p")),
            "QuestionAnswer": keys(answer),
            "ToolResult": keys(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false, images: [image], questionAnswers: [answer])),
        ]
    }
}
