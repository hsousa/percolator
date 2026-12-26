import Foundation

/// The turn a window of a conversation starts inside (242, #1610): its prompt, left out of the window, so a client folds
/// the turn's work under it before the older pages load. Beside the items, never one of them.
public struct CutTurn: Codable, Hashable, Sendable {
    /// Bytes of prompt text it carries; a longer prompt is cut (its item comes whole with its page).
    public static let maxPromptBytes = 64 * 1024

    public var prompt: UserMessage
    /// Absolute index of the newest turn result between the prompt and the window: the window starts in a turn the agent
    /// began on its own after it (a background task woke it). Nil: in the prompt's own turn.
    public var resultIndex: Int?

    public init(prompt: UserMessage, resultIndex: Int? = nil) {
        self.prompt = prompt
        self.resultIndex = resultIndex
        guard prompt.text.utf8.count > Self.maxPromptBytes else { return }
        var end = prompt.text.utf8.index(prompt.text.startIndex, offsetBy: Self.maxPromptBytes)
        while end.samePosition(in: prompt.text) == nil { end = prompt.text.utf8.index(before: end) }
        self.prompt.text = String(prompt.text[..<end])
    }
}
