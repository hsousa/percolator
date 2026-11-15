import PercolatorProtocol
import SwiftUI

/// A tool call as a one-liner (icon tile, monospaced summary, trailing result) that expands to its body.
public struct ToolLine: View {
    /// The symbol tile: the line's height (`RowHeightEstimator.toolLineHeight`).
    nonisolated static let tileSize = 18.0
    let tool: ToolRow
    /// Used where no `TranscriptRowState` is in the environment.
    @State private var localExpanded: Bool
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(tool: ToolRow) {
        self.tool = tool
        _localExpanded = State(initialValue: ToolSummary.opensExpanded(tool))
    }

    private var expanded: Bool {
        rowState?.isExpanded(tool.id, default: ToolSummary.opensExpanded(tool)) ?? localExpanded
    }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            if let rowState { rowState.toggle(tool.id, default: ToolSummary.opensExpanded(tool)) } else { localExpanded.toggle() }
        }
    }

    public var body: some View {
        let summary = ToolSummary(tool)
        VStack(alignment: .leading, spacing: Spacing.s) {
            Button { toggle() } label: {
                HStack(spacing: Spacing.m) {
                    Image(systemName: summary.symbol)
                        .font(.caption).frame(width: Self.tileSize, height: Self.tileSize)
                        .background(.quaternary, in: .rect(cornerRadius: 5))
                    Self.title(summary).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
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

    /// The title with its verb (`ToolSummary.lead`) medium and primary, the arguments after it secondary (#660); a title
    /// without one stays primary.
    @MainActor static func title(_ summary: ToolSummary) -> Text {
        guard let lead = summary.lead, summary.title.hasPrefix(lead) else { return Text(verbatim: summary.title) }
        return AgentMarkdown.joined([
            Text(verbatim: lead).fontWeight(.medium),
            Text(verbatim: String(summary.title.dropFirst(lead.count))).foregroundStyle(.secondary),
        ])
    }

    @ViewBuilder
    private func trailing(_ summary: ToolSummary) -> some View {
        switch summary.status {
        case .running:
            HStack(spacing: Spacing.s) {
                if let label = ToolActivityText.label(tool.activity) {
                    Text(verbatim: label).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                ProgressView().controlSize(.small)
            }
        case .failure:
            Label(summary.trailing ?? String(localized: "failed", bundle: #bundle), systemImage: "exclamationmark.triangle.fill")
                .font(TranscriptType.metadata).foregroundStyle(.statusError)
        case .success:
            if let text = summary.trailing {
                Text(verbatim: text).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

/// Sizes of an expanded tool body shared with `RowHeightEstimator` so the estimate cannot drift from the view.
enum ToolBodyMetrics {
    /// Tallest a result picture or the result text may draw, points.
    static let maxContentHeight = 240.0
}

/// What a tool shows when expanded.
struct ToolBody: View {
    let tool: ToolRow
    @Environment(\.transcriptFiles) private var files

    var body: some View {
        if let diff = EditDiff.lines(for: tool) {
            InlineDiffView(lines: diff, language: Languages.canonical(Self.fileExtension(of: tool)))
        } else if let result = tool.result {
            let pictures = ToolResultPictures.pictures(of: result)
            ForEach(pictures.indices, id: \.self) { index in
                picture(pictures[index].image, data: pictures[index].data, index: index)
            }
            ScrollView(.vertical) {
                Text(verbatim: result.content).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: ToolBodyMetrics.maxContentHeight)
            if result.truncated { Text("Output truncated", bundle: .module).font(.caption).foregroundStyle(.secondary) }
        } else if tool.input != .null {
            // Unknown tools: raw JSON.
            RawJSONTile(value: tool.input)
        }
    }

    /// A result picture; with the host's `transcriptFiles` a click opens the viewer (#477), with the call's `file_path` (a
    /// Read of an image) for Open in sidebar.
    @ViewBuilder private func picture(_ image: CGImage, data: Data, index: Int) -> some View {
        let drawn = Image(image, scale: 2, label: Text("Screenshot", bundle: .module))
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: ToolBodyMetrics.maxContentHeight, alignment: .leading)
        if let files {
            Button { files.view(.picture(data, path: Self.filePath(of: tool))) } label: { drawn.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help(Text("Open Picture", bundle: .module))
                .accessibilityLabel(Text("Open Picture", bundle: .module))
                .accessibilityIdentifier("tool-picture-\(tool.id)-\(index)")
        } else {
            drawn
        }
    }

    /// The call's `file_path`, if any.
    static func filePath(of tool: ToolRow) -> String? {
        guard let path = tool.input["file_path"]?.stringValue, !path.isEmpty else { return nil }
        return path
    }

    /// The extension of the call's `file_path`, if any.
    static func fileExtension(of tool: ToolRow) -> String? {
        guard let path = tool.input["file_path"]?.stringValue else { return nil }
        let ext = (path as NSString).pathExtension
        return ext.isEmpty ? nil : ext
    }
}
