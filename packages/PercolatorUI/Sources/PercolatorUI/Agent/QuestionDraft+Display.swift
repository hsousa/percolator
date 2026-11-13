import PercolatorClient

/// How the question card lays out and labels a `QuestionDraft` (the draft itself is Client's, kept by `AgentSession`).
extension QuestionDraft {
    private static let recommendedSuffix = " (Recommended)"

    /// Narrowest card content width that puts the preview pane beside the options; narrower, it stacks below them.
    static let previewBesideMinWidth = 560.0

    static func previewBeside(width: Double) -> Bool { width >= previewBesideMinWidth }

    /// The text the pane draws: a preview wrapped in one code fence (```lang … ```) loses the fence lines.
    static func previewText(_ preview: String) -> String {
        var lines = preview.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count >= 2, lines[0].hasPrefix("```"), lines[lines.count - 1] == "```" else { return preview }
        return lines.dropFirst().dropLast().joined(separator: "\n")
    }

    /// The bare key that picks an option: "1"…"9" for the first nine, none past them.
    static func digitKey(option: Int) -> Character? {
        (0..<9).contains(option) ? Character(String(option + 1)) : nil
    }

    /// Claude marks the option it suggests by ending its label with "(Recommended)".
    static func isRecommended(_ label: String) -> Bool { label.hasSuffix(recommendedSuffix) }

    static func displayLabel(_ label: String) -> String {
        isRecommended(label) ? String(label.dropLast(recommendedSuffix.count)) : label
    }
}
