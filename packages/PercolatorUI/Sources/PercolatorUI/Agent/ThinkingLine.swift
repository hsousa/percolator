import SwiftUI

/// `Thinking…` / `Thought ›`, expandable to the thought itself. A thought without text (its display omitted, signature
/// only) is a plain line: nothing to expand, so its height never changes; so is a thought of only headlines (#1291), which
/// shows them in the label's place. The thought's inline Markdown is drawn (`ThoughtText`).
public struct ThinkingLine: View {
    let text: String
    let isStreaming: Bool
    /// The row's id in the shared `TranscriptRowState`; empty keeps the expansion local.
    let id: String
    /// False inside a group or subagent, whose lines have no icon.
    let showsTile: Bool
    @State private var localExpanded = false
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptStyle) private var style

    public init(text: String, isStreaming: Bool, id: String = "", showsTile: Bool = true) {
        self.text = text
        self.isStreaming = isStreaming
        self.id = id
        self.showsTile = showsTile
    }

    var expandable: Bool { !text.isEmpty && !ThoughtText.showsWords(text, isStreaming: isStreaming) }

    var headlines: [String]? { ThoughtText.headlines(text) }

    private var expanded: Bool {
        guard expandable else { return false }
        guard let rowState, !id.isEmpty else { return localExpanded }
        return rowState.isExpanded(id, default: false)
    }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { Self.toggle(id, in: rowState, local: &localExpanded) }
    }

    /// Flips the shared flag when the row has an id and a store, else the local one.
    static func toggle(_ id: String, in rowState: TranscriptRowState?, local: inout Bool) {
        if let rowState, !id.isEmpty { rowState.toggle(id, default: false) } else { local.toggle() }
    }

    public var body: some View {
        if showsTile {
            LineStack(alignment: .top) { RowIcon(symbol: "brain") } content: { thought }
        } else {
            thought
        }
    }

    private var thought: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if expandable {
                Button { toggle() } label: {
                    HStack(spacing: Spacing.s) {
                        label
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
            } else {
                label
            }
            if expanded {
                // Upright behind a rule (#660): long italic runs read poorly.
                Text(ThoughtText.styled(text)).font(TranscriptType.thinking).lineSpacing(TranscriptType.thinkingLineSpacing)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, showsTile ? 0 : Spacing.l)
                    .overlay(alignment: .leading) {
                        // With a tile the bar hangs under its middle, left of the words.
                        Rectangle().fill(.quaternary).frame(width: 2)
                            .offset(x: showsTile ? -(style.line.gap + style.line.markSlot / 2 + 1) : 0)
                    }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var label: some View {
        Group {
            if let headlines {
                Text(ThoughtText.styled(ThoughtText.line(headlines))).frame(maxWidth: .infinity, alignment: .leading)
            } else if ThoughtText.showsWords(text, isStreaming: isStreaming) {
                Text(ThoughtText.styled(text)).frame(maxWidth: .infinity, alignment: .leading)
            } else if isStreaming {
                Text("Thinking…", bundle: .module)
            } else {
                Text("Thought", bundle: .module)
            }
        }
        .font(TranscriptType.prose).foregroundStyle(.secondary)
    }
}
