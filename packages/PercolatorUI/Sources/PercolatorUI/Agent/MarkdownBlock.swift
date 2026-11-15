import SwiftUI

/// Assistant text, drawn by our own renderer (ADR 0009). Streaming text is parsed incrementally (`StreamingMarkdown`:
/// finished blocks kept, the closed tail reparsed per update); finished text through `AgentMarkdownView`.
/// Full width of its container; the transcript's column (`ContentWidth.conversation`) bounds the line length.
/// With a `fileRow` and the host's `transcriptFiles` (#477), finished text links its files (`TranscriptFileLinks.rewrite`)
/// and shows its file images inline (`InlineFileImage`).
public struct MarkdownBlock: View {
    let text: String
    let isStreaming: Bool
    /// The transcript row this text is (thumbnails are cached per row); nil: no file links or inline images.
    let fileRow: String?
    /// A parse cache, not view state: losing it on cell reuse costs one full parse.
    @State private var streaming = StreamingMarkdown()
    @Environment(\.transcriptFiles) private var files

    public init(text: String, isStreaming: Bool, fileRow: String? = nil) {
        self.text = text
        self.isStreaming = isStreaming
        self.fileRow = fileRow
    }

    public var body: some View {
        Group {
            if isStreaming {
                AgentMarkdownBlocks(blocks: streaming.blocks(for: text), fileRow: nil)
            } else {
                // Until its finished parse lands (off main, #629) a reply that streamed keeps its streamed blocks.
                AgentMarkdownView(text: text, fileRow: files == nil ? nil : fileRow, streamed: streaming.lastBlocks(for: text))
                    .equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}
