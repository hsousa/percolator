import PercolatorProtocol
import SwiftUI

/// A tool call as a one-liner (icon tile, monospaced summary, trailing result) that expands to its body.
public struct ToolLine: View {
    let tool: ToolRow
    @State private var expanded: Bool

    public init(tool: ToolRow) {
        self.tool = tool
        _expanded = State(initialValue: ToolSummary(tool).expandsByDefault)
    }

    public var body: some View {
        let summary = ToolSummary(tool)
        VStack(alignment: .leading, spacing: Spacing.s) {
            Button { expanded.toggle() } label: {
                HStack(spacing: Spacing.m) {
                    Image(systemName: summary.symbol)
                        .font(.caption).frame(width: 18, height: 18)
                        .background(.quaternary, in: .rect(cornerRadius: 5))
                    Text(verbatim: summary.title).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Spacing.m)
                    trailing(summary)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
            .accessibilityIdentifier("tool-line-\(tool.id)")
            if expanded { ToolBody(tool: tool) }
        }
    }

    @ViewBuilder
    private func trailing(_ summary: ToolSummary) -> some View {
        switch summary.status {
        case .running:
            ProgressView().controlSize(.small)
        case .failure:
            Label(summary.trailing ?? String(localized: "failed", bundle: #bundle), systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.statusError)
        case .success:
            if let text = summary.trailing { Text(verbatim: text).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
    }
}

/// What a tool shows when expanded.
struct ToolBody: View {
    let tool: ToolRow

    var body: some View {
        if let diff = EditDiff.lines(for: tool) {
            InlineDiffView(lines: diff, language: Languages.canonical(Self.fileExtension(of: tool)))
        } else if let result = tool.result {
            ScrollView(.vertical) {
                Text(verbatim: result.content).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
            if result.truncated { Text("Output truncated", bundle: .module).font(.caption).foregroundStyle(.secondary) }
        } else if tool.input != .null {
            // Unknown tools: raw JSON.
            RawJSONTile(value: tool.input)
        }
    }

    /// The extension of the call's `file_path`, if any.
    static func fileExtension(of tool: ToolRow) -> String? {
        guard let path = tool.input["file_path"]?.stringValue else { return nil }
        let ext = (path as NSString).pathExtension
        return ext.isEmpty ? nil : ext
    }
}
