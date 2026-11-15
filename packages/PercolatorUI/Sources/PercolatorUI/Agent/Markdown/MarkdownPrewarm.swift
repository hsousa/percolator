import Foundation

/// Finished agent text parsed into `MarkdownBlockCache` and its code blocks highlighted into `CodeHighlightCache` off
/// the main thread when rows arrive or a page of history loads (#556), so a row scrolling into view never parses. A
/// row shown before its pass finishes parses as before (the caches take either result).
enum MarkdownPrewarm {
    /// Most texts one batch prepares: well under the caches' count limits, so the oldest of a big batch never evict
    /// the newest (shown first).
    static let batchLimit = 500

    /// The finished replies among `rows`, newest first (nearest the bottom, where reading starts), at most `limit`.
    static func texts(_ rows: some BidirectionalCollection<TranscriptRow>, limit: Int = batchLimit) -> [String] {
        Array(rows.reversed().lazy.compactMap { row in
            if case .text(_, let text, false, _, _) = row { text } else { nil }
        }.prefix(limit))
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

    /// Parses and highlights `texts` in order on a detached low-priority task. Fire and forget (never cancelled): it
    /// only fills caches.
    static func schedule(_ texts: [String], linkingFiles: Bool) {
        guard !texts.isEmpty else { return }
        Task.detached(priority: .utility) {
            for text in texts { prepare(text, linkingFiles: linkingFiles) }
        }
    }

    /// Fills the caches for one text, synchronously (call off the main thread).
    static func prepare(
        _ text: String, linkingFiles: Bool, blocks: MarkdownBlockCache = .shared,
        highlights: CodeHighlightCache = .shared, highlighter: any CodeHighlighter = HighlightedText.highlighter
    ) {
        for block in blocks.blocks(text, linkingFiles: linkingFiles) {
            if case .code(let code, let language) = block {
                _ = highlights.highlighted(code, language: language, highlighter: highlighter)
            }
        }
    }
}
