/// Where an attachment's token goes: replacing the selection (or at the end without one, or with one from an older text),
/// with a space before it when the character before isn't whitespace; the caret lands after it.
enum ComposerTokenInsertion {
    static func insert(_ token: String, into text: String, replacing range: Range<String.Index>?) -> (text: String, caret: String.Index) {
        var range = range ?? text.endIndex..<text.endIndex
        if range.upperBound > text.endIndex { range = text.endIndex..<text.endIndex }
        let needsSpace = range.lowerBound > text.startIndex && !text[text.index(before: range.lowerBound)].isWhitespace
        let inserted = (needsSpace ? " " : "") + token
        var result = text
        result.replaceSubrange(range, with: inserted)
        let offset = text.distance(from: text.startIndex, to: range.lowerBound) + inserted.count
        return (result, result.index(result.startIndex, offsetBy: offset))
    }
}
