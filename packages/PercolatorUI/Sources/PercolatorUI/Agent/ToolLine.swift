import PercolatorProtocol
import SwiftUI

/// A tool call as a one-liner (icon, monospaced summary, trailing result) that expands to its body.
public struct ToolLine: View {
    let tool: ToolRow
    /// Used where no `TranscriptRowState` is in the environment.
    @State private var localExpanded: Bool
    @Environment(\.transcriptRowState) private var rowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptStyle) private var style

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
        let expandable = ToolSummary.isExpandable(tool)
        VStack(alignment: .leading, spacing: Spacing.s) {
            if expandable {
                Button { toggle() } label: {
                    header(summary, chevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
                .accessibilityIdentifier("tool-line-\(tool.id)")
            } else {
                // Nothing more to show (#857): not a button, no chevron.
                header(summary, chevron: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("tool-line-\(tool.id)")
            }
            if let job = tool.job { jobLine(job) }
            if ToolLayout.showsGeneratedImage(tool) { generatedImage }
            if expandable && expanded {
                ToolBody(tool: tool, showsPictures: !ToolLayout.showsGeneratedImage(tool)).transition(.opacity)
            }
        }
    }

    /// `ToolLayout`'s generated image (#1310), outside the fold: the pictures, or the placeholder while it generates.
    @ViewBuilder private var generatedImage: some View {
        if let result = tool.result {
            ToolPictures(tool: tool, result: result)
        } else {
            BubbleMarkView(color: .brand)
                .frame(width: ToolBodyMetrics.placeholderMarkSize, height: ToolBodyMetrics.placeholderMarkSize)
                .frame(width: ToolBodyMetrics.maxContentHeight, height: ToolBodyMetrics.maxContentHeight)
                .transcriptContentBlock()
                .accessibilityHidden(true)
        }
    }

    /// The session's slot job (#1100), the twin of `ToolLayout`'s: under the title, wrapping, never cut; waiting tint
    /// while the job waits.
    private func jobLine(_ job: ToolJob) -> some View {
        Text(verbatim: ToolJobRules.text(job))
            .font(TranscriptType.metadata).monospacedDigit()
            .foregroundStyle(job.isWaiting ? AnyShapeStyle(Color.statusWaitingText) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, style.line.markSlot + style.line.gap)
            .padding(.top, ToolJobMetrics.gap - Spacing.s)
            .accessibilityIdentifier("tool-job-\(tool.id)")
    }

    private func header(_ summary: ToolSummary, chevron: Bool) -> some View {
        LineStack {
            RowIcon(symbol: summary.symbol)
        } content: {
            HStack(spacing: Spacing.m) {
                Self.title(summary).font(TranscriptType.prose.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: Spacing.m)
                trailing(summary)
                if chevron {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
        }
        .contentShape(.rect)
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
                if let status = ToolJobRules.status(of: tool) {
                    Text(verbatim: status).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(Color.statusWaitingText)
                        .lineLimit(1)
                } else if let label = ToolActivityText.label(tool.activity) {
                    Text(verbatim: label).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                ProgressView().controlSize(.small)
            }
        case .failure:
            Label(summary.trailing ?? String(localized: "failed", bundle: #bundle), systemImage: "exclamationmark.triangle.fill")
                .font(TranscriptType.metadata).foregroundStyle(.statusError)
        case .success:
            if let changes = summary.changes {
                HStack(spacing: Spacing.xs) {
                    Text(verbatim: changes.addedText).foregroundStyle(Color.diffAdded)
                    Text(verbatim: changes.removedText).foregroundStyle(Color.diffRemoved)
                }
                .font(TranscriptType.metadata).monospacedDigit()
                .accessibilityElement(children: .combine)
            } else if let text = summary.trailing {
                Text(verbatim: text).font(TranscriptType.metadata).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

/// Sizes of an expanded tool body shared by `ToolBody` and the drawn body (`ToolLayout`).
enum ToolBodyMetrics {
    /// Tallest a result picture or the result text may draw, points.
    static let maxContentHeight = 240.0
    /// The bubbles in an image's placeholder (#1310).
    static let placeholderMarkSize = 48.0
}

/// What a tool shows when expanded.
struct ToolBody: View {
    let tool: ToolRow
    /// False where the row already shows them (a generated image).
    var showsPictures = true

    var body: some View {
        if let denial = tool.denial {
            Text(verbatim: denial.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let diff = EditDiff.lines(for: tool) {
            InlineDiffView(lines: diff, language: Languages.canonical(ToolFile.fileExtension(of: tool)))
        } else if let result = tool.result {
            if showsPictures { ToolPictures(tool: tool, result: result) }
            if result.leftOut == true {
                LeftOutOutputNote(toolID: tool.id, result: result)
            } else if !tool.resultRepeatsDenial {
                ScrollView(.vertical) {
                    Text(verbatim: result.content.trimmingBlankLines).font(TranscriptType.code).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: ToolBodyMetrics.maxContentHeight)
                .padding(RawJSONTileMetrics.padding)
                .transcriptContentBlock()
                if result.showsTruncationNote { Text("Output truncated", bundle: .module).font(.caption).foregroundStyle(.secondary) }
            }
        } else if tool.input != .null {
            // Unknown tools: raw JSON.
            RawJSONTile(value: tool.input)
        }
    }

}

/// A result's pictures.
struct ToolPictures: View {
    let tool: ToolRow
    let result: ToolResult
    @Environment(\.transcriptFiles) private var files

    var body: some View {
        let pictures = ToolResultPictures.pictures(of: result)
        ForEach(pictures.indices, id: \.self) { index in
            picture(pictures[index].image, data: pictures[index].data, index: index)
        }
    }

    /// A result picture; with the host's `transcriptFiles` a click opens the viewer (#477), with the call's file (a Read of
    /// an image, a generated image) for Open in sidebar.
    @ViewBuilder private func picture(_ image: CGImage, data: Data, index: Int) -> some View {
        let drawn = Image(image, scale: 2, label: Text("Screenshot", bundle: .module))
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: ToolBodyMetrics.maxContentHeight, alignment: .leading)
        if let files {
            Button { files.view(ToolFile.viewerSource(of: tool, data: data)) } label: { drawn.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help(Text("Open Picture", bundle: .module))
                .accessibilityLabel(Text("Open Picture", bundle: .module))
                .accessibilityIdentifier("tool-picture-\(tool.id)-\(index)")
        } else {
            drawn
        }
    }

}

extension ToolResult {
    /// "Output truncated" goes under an end-cut result only: a middle cut (`omittedBytes`, protocol 143) carries its
    /// own `… [N bytes omitted] …` line, and a note under its real tail would read as if the end were cut.
    var showsTruncationNote: Bool { truncated && omittedBytes == nil }
}
