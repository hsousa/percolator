import SwiftUI

/// A detail's Markdown (#1659, spec "Detail"): the transcript's blocks from the panels' own parses
/// (`MarkdownParses.panels`: a line break stays one, punctuation stays as written). While a redrawn text parses, the
/// previous one stays, so a refresh never flashes a skeleton or moves the scroll position.
struct PanelMarkdown: View {
    let text: String
    @State private var previous = PanelMarkdownPrevious()
    @Environment(\.markdownParses) private var injected

    var body: some View {
        let parses = injected ?? .panels
        AgentMarkdownView(text: text, fileRow: nil, streamed: previous.blocks(before: text, in: parses.cache))
            .equatable()
            .environment(\.markdownParses, parses)
            .environment(\.stepsProse, true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

/// The blocks of the text shown before the current one: a cache, not view state (as `StreamingMarkdown`).
@MainActor final class PanelMarkdownPrevious {
    private var text: String?
    private var blocks: [AgentMarkdownBlock]?

    /// What `text` shows until it is parsed: the last text's blocks, or an earlier one's when that never parsed.
    func blocks(before text: String, in cache: MarkdownBlockCache) -> [AgentMarkdownBlock]? {
        if let last = self.text, last != text { blocks = cache.cached(last, linkingFiles: false) ?? blocks }
        self.text = text
        return blocks
    }
}
