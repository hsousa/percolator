extension String {
    /// Without leading blank lines and trailing whitespace, which would draw as empty lines. The first line's
    /// indentation stays.
    var trimmingBlankLines: String {
        guard let last = lastIndex(where: { !$0.isWhitespace }) else { return "" }
        let head = self[...last]
        guard let first = head.firstIndex(where: { !$0.isWhitespace }) else { return "" }
        let start = head[..<first].lastIndex(where: \.isNewline).map(head.index(after:)) ?? head.startIndex
        return String(head[start...])
    }
}
