import Foundation

/// Parsing deeply nested Markdown safely (#1659): swift-markdown and `AgentMarkdown.Builder` recurse once per level, and
/// about 200 nested quotes overflow a background thread's 512 KB. Text that could nest that deep parses on a thread with room for it;
/// past `maxLevels` it isn't parsed at all.
enum MarkdownNesting {
    /// Levels any thread has room for.
    static let safeLevels = 40
    static let maxLevels = 10_000
    /// Quotes nested deeper are nobody's text: each level indents, so the block would leave the screen.
    static let maxQuotes = 32
    /// More than a debug build's parse takes per level.
    static let stackPerLevel = 12 << 10

    /// At least as many levels as `text` can nest, and the most quotes one line opens. Blocks nest by what a line starts with
    /// (quote and list markers, indentation), inline markup by its delimiters up to a blank line.
    static func bound(_ text: String) -> (levels: Int, quotes: Int) {
        var blocks = 0, quotes = 0, inline = 0
        var prefix = 0, lineQuotes = 0, delimiters = 0
        var inPrefix = true, blank = true
        func endLine() {
            blocks = max(blocks, prefix)
            quotes = max(quotes, lineQuotes)
            inline = max(inline, delimiters)
            if blank { delimiters = 0 }
            (prefix, lineQuotes, inPrefix, blank) = (0, 0, true, true)
        }
        for byte in text.utf8 {
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
                endLine()
                continue
            }
            if inPrefix {
                switch byte {
                case UInt8(ascii: ">"): (prefix, lineQuotes) = (prefix + 1, lineQuotes + 1)
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "*"), UInt8(ascii: "."),
                     UInt8(ascii: ")"), UInt8(ascii: "0") ... UInt8(ascii: "9"): prefix += 1
                default: inPrefix = false
                }
            }
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"): break
            case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "["): (delimiters, blank) = (delimiters + 1, false)
            default: blank = false
            }
        }
        endLine()
        return (blocks + inline, quotes)
    }

    /// `parse()` with room for `text`'s nesting; nil: too deep to parse.
    static func parse<Result: Sendable>(_ text: String, _ parse: @escaping @Sendable () -> Result) -> Result? {
        let bound = bound(text)
        guard bound.levels <= maxLevels, bound.quotes <= maxQuotes else { return nil }
        guard bound.levels > safeLevels else { return parse() }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result?
        let thread = Thread {
            result = parse()
            done.signal()
        }
        // Whole pages, as `stackSize` needs.
        thread.stackSize = max(1 << 20, (bound.levels * stackPerLevel + 0xFFFF) & ~0xFFFF)
        thread.qualityOfService = .userInitiated
        thread.start()
        done.wait()
        return result
    }
}
