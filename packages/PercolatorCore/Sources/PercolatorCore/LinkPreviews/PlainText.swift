import Foundation

private extension Character {
    var isLetterOrNumber: Bool { isLetter || isNumber }
}

enum PlainText {
    /// Markdown reduced to one line of plain text, at most `limit` characters (cut on a word boundary, `…` appended).
    /// nil when nothing is left after cleanup.
    static func excerpt(_ markdown: String, limit: Int) -> String? {
        var text = markdown.replacing(/<!--.*?-->/.dotMatchesNewlines(), with: " ")
        text = text.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
        let chars = Array(text)
        var kept = ""
        for (index, char) in chars.enumerated() {
            if "#*`".contains(char) { continue }
            // `_` inside a word (snake_case) stays; at a word boundary it is an emphasis marker.
            if char == "_" {
                let inWord = index > 0 && index + 1 < chars.count && chars[index - 1].isLetterOrNumber && chars[index + 1].isLetterOrNumber
                if !inWord { continue }
            }
            kept.append(char)
        }
        text = kept
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty, limit > 0 else { return nil }
        return truncated(collapsed, limit: limit)
    }

    /// `collapsed` (single-line, whitespace-collapsed) cut to at most `limit` characters on a word boundary, `…` appended.
    static func truncated(_ collapsed: String, limit: Int) -> String {
        guard collapsed.count > limit else { return collapsed }
        let head = collapsed.prefix(limit - 1)
        let atBoundary = collapsed[head.endIndex].isWhitespace
        let cut = atBoundary ? head : (head.lastIndex(of: " ").map { head[..<$0] } ?? head)
        return String(cut) + "…"
    }
}
