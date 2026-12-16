import PercolatorProtocol
import SwiftUI

enum SubagentSummary {
    static func text(for tool: ToolRow) -> String {
        // The row already says "Subagent", so an unnamed one shows only its counts.
        let name = tool.input["subagent_type"]?.stringValue ?? tool.input["description"]?.stringValue
        let count = tool.children.reduce(0) { $0 + $1.toolRows.count }
        let tools = count == 1 ? String(localized: "1 tool", bundle: #bundle) : String(localized: "\(count) tools", bundle: #bundle)
        let state = if tool.denial != nil {
            String(localized: "not run", bundle: #bundle)
        } else if tool.isAbandoned {
            String(localized: "interrupted", bundle: #bundle)
        } else if tool.result == nil {
            String(localized: "running", bundle: #bundle)
        } else {
            String(localized: "done", bundle: #bundle)
        }
        return ([name].compactMap(\.self) + [tools, state]).joined(separator: " · ")
    }
}

/// A card (#1441, `TranscriptCard`): `◇ Subagent code-reviewer · 3 tools · done` on its band, expanding into the nested
/// transcript inset by the card padding (the drawn twin: `ToolLayout.subagent`).
struct SubagentBlock: View {
    let tool: ToolRow
    @State private var localExpanded = false
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openTask) private var openTask
    @Environment(\.taskKeysByToolUse) private var taskKeys
    @Environment(\.transcriptStyle) private var style

    private var stateKey: String { tool.id + TranscriptRowState.subagentSuffix }

    private var expanded: Bool { rowState?.isExpanded(stateKey, default: false) ?? localExpanded }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            if let rowState { rowState.toggle(stateKey, default: false) } else { localExpanded.toggle() }
        }
    }

    var body: some View {
        TranscriptCard(header: { headerButton }, content: expanded ? nestedRows : nil)
    }

    private var headerButton: some View {
        Button { toggle() } label: {
            LineStack {
                RowIcon(symbol: "diamond")
            } content: {
                HStack(spacing: Spacing.m) {
                    Text("Subagent", bundle: .module).font(TranscriptType.prose).fontWeight(.medium)
                    Text(verbatim: SubagentSummary.text(for: tool)).font(TranscriptType.prose).monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: Spacing.m)
                    if tool.isRunning {
                        if let label = ToolActivityText.label(tool.activity) {
                            Text(verbatim: label).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        ProgressView().controlSize(.small)
                    } else if tool.isFailed {
                        Image(systemName: "exclamationmark.triangle.fill").font(TranscriptType.metadata)
                            .foregroundStyle(.statusError).accessibilityLabel(Text("failed", bundle: .module))
                    }
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
        .accessibilityIdentifier("tool-line-\(tool.id)")
    }

    /// Open in Tasks at the header's text, then the nested rows.
    private var nestedRows: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let openTask, let key = taskKeys[tool.id] {
                Button { openTask(key) } label: { Text("Open in Tasks", bundle: .module) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .padding(.leading, style.line.markSlot + style.line.gap)
                    .accessibilityIdentifier("open-in-tasks")
            }
            ForEach(tool.children) { child in TranscriptRowView(row: child, retry: nil) }
                // Nested messages get no action strip.
                .environment(\.messageActionsEnabled, false)
        }
        .transition(.opacity)
    }
}
