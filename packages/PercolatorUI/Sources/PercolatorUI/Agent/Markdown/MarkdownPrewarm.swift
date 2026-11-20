import Foundation

/// Finished agent text parsed into `MarkdownBlockCache` and its code blocks highlighted into `CodeHighlightCache` off
/// the main thread when the iOS stack's rows arrive or a page of history loads (#556), so a row scrolling into view
/// finds its blocks.
enum MarkdownPrewarm {
    /// Most texts one batch prepares: well under the caches' count limits, so the oldest of a big batch never evict
    /// the newest (shown first).
    static let batchLimit = 500

    /// The finished replies among `rows` (nested ones too: a subagent's), newest first (nearest the bottom, where reading
    /// starts), at most `limit`.
    static func texts(_ rows: some BidirectionalCollection<TranscriptRow>, limit: Int = batchLimit) -> [String] {
        Array(rows.reversed().lazy.flatMap { texts(in: $0) }.prefix(limit))
    }

    /// The finished reply texts `row` draws: its own, else those of a tool row's children, in order.
    static func texts(in row: TranscriptRow) -> [String] {
        switch row {
        case .text(_, let text, false, _, _): [text]
        case .tool, .toolGroup: row.toolRows.flatMap { $0.children.flatMap { texts(in: $0) } }
        default: []
        }
    }

    /// How many finished replies `rows` holds (no copies).
    static func finishedCount(_ rows: some Collection<TranscriptRow>) -> Int {
        rows.count { if case .text(_, _, false, _, _) = $0 { true } else { false } }
    }

    /// Parses and highlights `texts` in order on a detached low-priority task (`MarkdownParses.prewarm`), then lands
    /// (a view waiting on one of them looks again). Fire and forget (never cancelled): it only fills caches.
    @MainActor static func schedule(_ texts: [String], linkingFiles: Bool, parses: MarkdownParses = .shared) {
        parses.prewarm(texts, linkingFiles: linkingFiles)
    }

    /// Fills the caches for one text, synchronously (call off the main thread).
    static func prepare(
        _ text: String, linkingFiles: Bool, blocks: MarkdownBlockCache = .shared,
        highlights: CodeHighlightCache = .shared, highlighter: any CodeHighlighter = HighlightedText.highlighter
    ) {
        for block in blocks.cached(text, linkingFiles: linkingFiles) ?? blocks.parse(text, linkingFiles: linkingFiles) {
            if case .code(let code, let language) = block {
                _ = highlights.highlighted(code, language: language, highlighter: highlighter)
            }
        }
    }
}
