import MarkdownView
import SwiftUI

/// Assistant text. Streaming text goes through MarkdownView's incremental reader (until #553); finished text through
/// our own renderer (`AgentMarkdownView`, ADR 0009).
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
                AgentMarkdownView(text: text, fileRow: files == nil ? nil : fileRow).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .onChange(of: isStreaming) { _, streaming in if !streaming { source.finishStreaming() } }
    }
}
