import MarkdownView
import SwiftUI

/// Assistant text. Streaming text goes through MarkdownView's incremental reader; finished text through plain
/// `MarkdownView`, except top-level tables, which `MarkdownSegments` lifts out into a cheap `MarkdownTableView`.
/// Full width of its container; the transcript's column (`ContentWidth.conversation`) bounds the line length.
public struct MarkdownBlock: View {
    let text: String
    let isStreaming: Bool
    @State private var source = StreamingMarkdownSource()

    public init(text: String, isStreaming: Bool) {
        self.text = text
        self.isStreaming = isStreaming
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
                FinishedMarkdown(text: text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .onChange(of: isStreaming) { _, streaming in if !streaming { source.finishStreaming() } }
    }
}

/// Equatable on its text, so the markdown is split and parsed again only when the text changes.
private struct FinishedMarkdown: View, Equatable {
    let text: String

    var body: some View {
        let segments = MarkdownSegments.split(text)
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

    private func rendered(_ markdown: String) -> some View {
        MarkdownView(markdown).markdownCodeBlockStyle(HighlightedCodeBlockStyle(highlighter: HighlightedText.highlighter))
    }
}
