import SwiftUI

/// A finished agent message drawn by our own renderer (ADR 0009): its blocks from `MarkdownBlockCache`, drawn by
/// `AgentMarkdownBlocks`. Equatable on its text and row, so the text is rewritten and its blocks looked up again only
/// when they change.
struct AgentMarkdownView: View, Equatable {
    let text: String
    /// The transcript row (thumbnails are cached per row); nil: no file links, file images stay prose.
    let fileRow: String?

    var body: some View {
        let blocks = fileRow == nil
            ? MarkdownBlockCache.shared.blocks(text, imageScheme: nil)
            : MarkdownBlockCache.shared.blocks(TranscriptFileLinks.rewritten(text), imageScheme: TranscriptFileLinks.scheme)
        AgentMarkdownBlocks(blocks: blocks, fileRow: fileRow)
    }
}

/// Agent Markdown blocks (finished or streaming): prose as `ProseText`, code as `HighlightedCodeBlock`, tables as
/// `MarkdownTableView`, file images as `InlineFileImage`.
struct AgentMarkdownBlocks: View {
    let blocks: [AgentMarkdownBlock]
    /// The transcript row file images are cached under; nil: no images (streaming text has none).
    let fileRow: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let prose): ProseText(prose: prose)
                case .code(let code, let language):
                    HighlightedCodeBlock(highlighter: HighlightedText.highlighter, code: code, language: language)
                case .table(let table): MarkdownTableView(table: table)
                case .rule: Divider()
                case .image(let path, let caption):
                    if let fileRow { InlineFileImage(path: path, caption: caption, row: fileRow) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
