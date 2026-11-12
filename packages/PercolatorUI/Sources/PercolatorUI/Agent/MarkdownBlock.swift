import MarkdownView
import SwiftUI

/// Assistant text. Streaming text goes through MarkdownView's incremental reader; finished text through plain
/// `MarkdownView`, except top-level tables, which `MarkdownSegments` lifts out into a cheap `MarkdownTableView`.
/// Full width of its container; the transcript's column (`ContentWidth.conversation`) bounds the line length.
/// With a `fileRow` and the host's `transcriptFiles` (#477), finished text links its files (`TranscriptFileLinks.rewrite`)
/// and shows its file images inline (`InlineFileImage`).
public struct MarkdownBlock: View {
    let text: String
    let isStreaming: Bool
    /// The transcript row this text is (thumbnails are cached per row); nil: no file links or inline images.
    let fileRow: String?
    @State private var source = StreamingMarkdownSource()
    @Environment(\.transcriptFiles) private var files

    public init(text: String, isStreaming: Bool, fileRow: String? = nil) {
        self.text = text
        self.isStreaming = isStreaming
        self.fileRow = fileRow
    }

    public var body: some View {
        Group {
            if isStreaming {
                StreamingMarkdownReader(source) { parseResult in
                    MarkdownView(parseResult)
                        .markdownCodeBlockStyle(HighlightedCodeBlockStyle(highlighter: HighlightedText.highlighter))
                }
                .onAppear { source.text = text }
                .onChange(of: text) { _, new in source.text = new }
            } else {
                FinishedMarkdown(text: text, fileRow: files == nil ? nil : fileRow)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .onChange(of: isStreaming) { _, streaming in if !streaming { source.finishStreaming() } }
    }
}

/// Equatable on its text and row, so the markdown is rewritten, split and parsed again only when they change.
private struct FinishedMarkdown: View, Equatable {
    let text: String
    let fileRow: String?

    var body: some View {
        let markdown = fileRow == nil ? text : TranscriptFileLinks.rewritten(text)
        let segments = MarkdownSegments.split(markdown)
        if segments.count == 1, case .markdown(let markdown) = segments[0] {
            rendered(markdown)
        } else {
            // MarkdownView's spacing between top-level blocks.
            VStack(alignment: .leading, spacing: Spacing.m) {
                ForEach(segments.indices, id: \.self) { index in
                    switch segments[index] {
                    case .markdown(let markdown): rendered(markdown)
                    case .table(let table): MarkdownTableView(table: table)
                    }
                }
            }
        }
    }

    @ViewBuilder private func rendered(_ markdown: String) -> some View {
        let view = MarkdownView(markdown).markdownCodeBlockStyle(HighlightedCodeBlockStyle(highlighter: HighlightedText.highlighter))
        if let fileRow {
            view.markdownElementRenderer(.image(InlineFileImageRenderer(row: fileRow), urlScheme: TranscriptFileLinks.scheme))
        } else {
            view
        }
    }
}
