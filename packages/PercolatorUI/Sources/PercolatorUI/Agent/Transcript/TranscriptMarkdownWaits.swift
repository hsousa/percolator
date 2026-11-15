import Foundation

/// The transcript table's view of finished replies not parsed yet (#629): such a row is never measured (its cell would
/// show a skeleton) and its reports are ignored; it asks `MarkdownParses` for its text and is re-measured when the
/// parse lands. AppKit-free.
@MainActor final class TranscriptMarkdownWaits {
    let parses: MarkdownParses
    /// Whether finished text links its files (the cells' `transcriptFiles`); part of every text's cache key.
    var linkingFiles = false
    /// Rows whose parses were asked for, and how many of them haven't landed.
    private var remaining: [String: Int] = [:]
    var awaiting: Set<String> { Set(remaining.keys) }

    init(parses: MarkdownParses) { self.parses = parses }

    /// The finished reply texts `item` draws that aren't parsed: its own, or those nested in a tool row (a subagent's).
    /// Looked up each time (a hash per text, no copy): an eviction shows at once.
    func pendingTexts(_ item: TranscriptItem) -> [String] {
        guard case .row(let row) = item else { return [] }
        return MarkdownPrewarm.texts(in: row).filter { parses.cache.cached($0, linkingFiles: linkingFiles) == nil }
    }

    /// Asks for the parses of `texts`, row `id`'s (once while they are in flight); `landed` runs on main once all are
    /// cached.
    func request(_ texts: [String], for id: String, landed: @escaping @MainActor (String) -> Void) {
        guard !texts.isEmpty, remaining[id] == nil else { return }
        remaining[id] = texts.count
        for text in texts {
            parses.request(text, linkingFiles: linkingFiles) { [weak self] in
                guard let self, let left = self.remaining[id] else { return }
                if left > 1 {
                    self.remaining[id] = left - 1
                } else {
                    self.remaining[id] = nil
                    landed(id)
                }
            }
        }
    }

    /// `text` parsed here, on the main thread: a row the transcript shows on its first fill.
    func parseNow(_ text: String) { _ = parses.parseNow(text, linkingFiles: linkingFiles) }

    /// Rows gone: their waits end without a landing.
    func prune(keeping ids: Set<String>) {
        remaining = remaining.filter { ids.contains($0.key) }
    }
}
