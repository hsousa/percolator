import SwiftUI

/// `▸ Thinking…` / `▸ Thought`, expandable to the thought itself.
public struct ThinkingLine: View {
    let text: String
    let isStreaming: Bool
    /// The row's id in the shared `TranscriptRowState`; empty keeps the expansion local.
    let id: String
    @State private var localExpanded = false
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(text: String, isStreaming: Bool, id: String = "") {
        self.text = text
        self.isStreaming = isStreaming
        self.id = id
    }

    private var expanded: Binding<Bool> {
        guard let rowState, !id.isEmpty else { return $localExpanded }
        let shared = rowState.binding(id, default: false)
        return Binding(get: { shared.wrappedValue }, set: { value in
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { shared.wrappedValue = value }
        })
    }

    public var body: some View {
        DisclosureGroup(isExpanded: expanded) {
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
