import SwiftUI

/// `▸ Thinking…` / `▸ Thought`, expandable to the thought itself.
public struct ThinkingLine: View {
    let text: String
    let isStreaming: Bool
    @State private var expanded = false

    public init(text: String, isStreaming: Bool) {
        self.text = text
        self.isStreaming = isStreaming
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(verbatim: text).font(.callout).italic().foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Group {
                if isStreaming { Text("Thinking…", bundle: .module) } else { Text("Thought", bundle: .module) }
            }
            .font(.callout).italic().foregroundStyle(.secondary)
        }
    }
}
