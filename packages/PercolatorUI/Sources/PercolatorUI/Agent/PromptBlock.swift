import PercolatorProtocol
import SwiftUI

/// A user prompt: heading-weight text with a leading rule in the accent colour, and a caption above.
public struct PromptBlock: View {
    let message: UserMessage

    public init(message: UserMessage) { self.message = message }

    public var body: some View {
        // The rule's width and the gap after it are `TranscriptRowView.promptTextInset`: change them together.
        HStack(alignment: .top, spacing: Spacing.l) {
            RoundedRectangle(cornerRadius: 1.5).fill(.tint).frame(width: 3)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("You", bundle: .module).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: message.text).font(.headline).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
