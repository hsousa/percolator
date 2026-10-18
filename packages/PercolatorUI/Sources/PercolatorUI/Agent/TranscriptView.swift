import PercolatorProtocol
import SwiftUI

/// The document-style transcript: a lazy stack that follows its newest output while pinned (`TranscriptPin`).
public struct TranscriptView: View {
    let rows: [TranscriptRow]
    let isTurnActive: Bool
    let retry: (() -> Void)?
    let hasMore: Bool
    let isLoadingOlder: Bool
    /// Prepends older rows; true only if any were.
    let loadOlder: (@MainActor @Sendable () async -> Bool)?
    /// Changes each time the person sends a prompt from this surface: the transcript re-pins and scrolls to the bottom.
    let followRequest: Int
    @State private var pin = TranscriptPin()
    @State private var phase: ScrollPhase = .idle

    public init(
        rows: [TranscriptRow], isTurnActive: Bool, retry: (() -> Void)?,
        hasMore: Bool = false, isLoadingOlder: Bool = false, loadOlder: (@MainActor @Sendable () async -> Bool)? = nil,
        followRequest: Int = 0
    ) {
        self.rows = rows
        self.isTurnActive = isTurnActive
        self.retry = retry
        self.hasMore = hasMore
        self.isLoadingOlder = isLoadingOlder
        self.loadOlder = loadOlder
        self.followRequest = followRequest
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.l) {
                    if hasMore, let loadOlder {
                        LoadEarlierButton(isLoading: isLoadingOlder) {
                            // Older rows land above the viewport; scroll back to the row that was on top so nothing jumps.
                            // Nothing prepended (failure, stale page, cancellation): leave the scroll position alone.
                            let anchor = rows.first?.id
                            // The person is reading back: rows landing above must not drag the view to the bottom.
                            pin.release()
                            Task {
                                if await loadOlder(), let anchor { proxy.scrollTo(anchor, anchor: .top) }
                            }
                        }
                    }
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
            .onScrollPhaseChange { _, new in
                phase = new
                pin.userScrolling = new == .tracking || new == .interacting || new == .decelerating
            }
            .onScrollGeometryChange(for: TranscriptPin.Geometry.self) { geometry in
                TranscriptPin.Geometry(
                    offset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height, containerHeight: geometry.containerSize.height
                )
            } action: { _, geometry in
                // An animated scroll (Jump to latest) is already on its way down; following would cut it short.
                if pin.observe(geometry), phase != .animating { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: isTurnActive) { _, active in
                // A new turn re-pins: the person just sent something and wants to watch the answer.
                if active { follow(proxy) }
            }
            .onChange(of: followRequest) { follow(proxy) }
            .onChange(of: lastPromptID) { _, id in
                // The person's own message landed (from here or another client): show it and what answers it.
                if id != nil { follow(proxy) }
            }
            .overlay(alignment: .bottom) {
                if !pin.isPinned {
                    JumpToLatestPill {
                        pin.repin()
                        withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    }
                    .padding(.bottom, Spacing.m)
                }
            }
        }
        .accessibilityIdentifier("transcript")
    }

    private static let bottomID = "transcript-bottom"

    private var lastPromptID: String? {
        rows.last { if case .prompt = $0 { true } else { false } }?.id
    }

    private func follow(_ proxy: ScrollViewProxy) {
        pin.repin()
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }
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
