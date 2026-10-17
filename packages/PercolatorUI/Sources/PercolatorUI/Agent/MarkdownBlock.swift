import MarkdownView
import SwiftUI

/// Assistant text. Streaming text goes through MarkdownView's incremental reader; finished text through plain
/// `MarkdownView`. Full width with a readable maximum line length.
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
                MarkdownView(text)
                    .markdownCodeBlockStyle(HighlightedCodeBlockStyle(highlighter: HighlightedText.highlighter))
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .onChange(of: isStreaming) { _, streaming in if !streaming { source.finishStreaming() } }
    }
}
