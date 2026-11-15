import Foundation

/// Finished agent text parsed into `MarkdownBlockCache` and its code blocks highlighted into `CodeHighlightCache` off
/// the main thread when rows arrive or a page of history loads (#556), so a row scrolling into view finds its blocks. A
/// row shown before its pass finishes waits for its own off-main parse (`MarkdownParses`, #629).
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
        case .tool(let tool): tool.children.flatMap { texts(in: $0) }
        default: []
        }
    }

    /// What `TranscriptTable.apply` prepares for `diff`: the finished replies it inserted or changed.
    static func texts(_ items: [TranscriptItem], _ diff: TranscriptItemDiff, limit: Int = batchLimit) -> [String] {
        texts(rows(items, at: diff.inserted.union(diff.reloaded)), limit: limit)
    }

    /// How many finished replies `rows` holds (no copies).
    static func finishedCount(_ rows: some Collection<TranscriptRow>) -> Int {
        rows.count { if case .text(_, _, false, _, _) = $0 { true } else { false } }
    }

    /// The transcript rows at `indexes` of `items`.
    static func rows(_ items: [TranscriptItem], at indexes: IndexSet) -> [TranscriptRow] {
        indexes.compactMap { index in
            guard items.indices.contains(index), case .row(let row) = items[index] else { return nil }
            return row
        }
    }

    /// Parses and highlights `texts` in order on a detached low-priority task (`MarkdownParses.prewarm`), then lands
    /// (a view waiting on one of them looks again). Fire and forget (never cancelled): it only fills caches. Rows near
    /// the viewport don't wait for it: the table asks `MarkdownParses` for those at `.userInitiated` (#629).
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
