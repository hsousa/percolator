import PercolatorProtocol
import SwiftUI

/// The document-style transcript: a lazy stack that sticks to the bottom while the person is at the bottom.
public struct TranscriptView: View {
    let rows: [TranscriptRow]
    let isTurnActive: Bool
    let retry: (() -> Void)?
    @State private var pinned = true

    public init(rows: [TranscriptRow], isTurnActive: Bool, retry: (() -> Void)?) {
        self.rows = rows
        self.isTurnActive = isTurnActive
        self.retry = retry
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.l) {
                    ForEach(rows) { row in
                        TranscriptRowView(row: row, retry: retry).id(row.id)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, Spacing.xxl)
                .padding(.vertical, Spacing.xl)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 24
            } action: { _, atBottom in
                pinned = atBottom
            }
            .onChange(of: isTurnActive) { _, active in
                // A new turn re-pins: the person just sent something and wants to watch the answer.
                if active { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !pinned {
                    JumpToLatestPill { withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
                        .padding(.bottom, Spacing.m)
                }
            }
        }
        .accessibilityIdentifier("transcript")
    }

    private static let bottomID = "transcript-bottom"
}

struct TranscriptRowView: View {
    let row: TranscriptRow
    let retry: (() -> Void)?

    var body: some View {
        switch row {
        case .prompt(let message): PromptBlock(message: message)
        case .text(_, let text, let streaming): MarkdownBlock(text: text, isStreaming: streaming)
        case .thinking(_, let text, let streaming): ThinkingLine(text: text, isStreaming: streaming)
        case .tool(let tool):
            if tool.name == "Task" || tool.name == "Agent" { SubagentBlock(tool: tool) } else { ToolLine(tool: tool) }
        case .turn(_, let result): TurnFooter(result: result)
        case .exit(_, let exit): ExitRow(exit: exit, retry: retry)
        case .agentExit(let exit): ExitRow(exit: exit, retry: retry)
        case .notice(_, let value):
            RawJSONTile(value: value, caption: "Unrecognized output")
        }
    }
}
