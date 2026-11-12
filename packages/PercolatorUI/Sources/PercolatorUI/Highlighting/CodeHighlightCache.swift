import Foundation

/// Highlighted code blocks by language and code, so a block re-hosted or prepared ahead (#556) never highlights again.
/// Thread-safe (NSCache): `MarkdownPrewarm` fills it off the main thread.
final class CodeHighlightCache: @unchecked Sendable {  // NSCache is thread-safe.
    /// Cost = code UTF-8 bytes × `costPerByte` (key copy + coloured runs).
    static let shared = CodeHighlightCache(countLimit: 2000, totalCostLimit: 32 << 20)
    static let costPerByte = 8

    private final class Box: Sendable {
        let text: AttributedString
        init(_ text: AttributedString) { self.text = text }
    }

    private let cache = NSCache<NSString, Box>()

    init(countLimit: Int, totalCostLimit: Int = 0) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    private static func key(_ code: String, _ language: String?) -> NSString { "\(language ?? "")\n\(code)" as NSString }

    func text(_ code: String, language: String?) -> AttributedString? {
        cache.object(forKey: Self.key(code, language))?.text
    }

    func store(_ text: AttributedString, code: String, language: String?) {
        cache.setObject(Box(text), forKey: Self.key(code, language), cost: code.utf8.count * Self.costPerByte)
    }

    /// The cached highlight, else highlights now (synchronously: call off the main thread) and caches it. Oversized
    /// blocks are cached plain without asking the highlighter.
    func highlighted(_ code: String, language: String?, highlighter: any CodeHighlighter) -> AttributedString {
        if let hit = text(code, language: language) { return hit }
        let spans = code.utf16.count <= HighlightedText.maxHighlightedLength
            ? highlighter.spans(for: code, language: language) : []
        let result = HighlightedText.attributed(code, spans: spans)
        store(result, code: code, language: language)
        return result
    }
}
