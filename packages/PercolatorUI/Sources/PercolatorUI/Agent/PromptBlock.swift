import PercolatorProtocol
import SwiftUI

/// A user prompt: heading-weight text with a leading rule in the project tint, and a caption above.
public struct PromptBlock: View {
    let message: UserMessage
    @Environment(\.projectTint) private var tint

    public init(message: UserMessage) { self.message = message }

    public var body: some View {
        HStack(alignment: .top, spacing: Spacing.l) {
            RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("You", bundle: .module).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: message.text).font(.headline).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
