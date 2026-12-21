import PercolatorProtocol
import SwiftUI

/// The document-style transcript: follows its newest output while pinned (`TranscriptPin`), keeps the reading position
/// otherwise, and shows a Latest pill while not pinned. The rows are drawn cells in a host that builds only what shows:
/// `TranscriptTable` on macOS, `TranscriptCollection` on iOS (#984), both over `TranscriptHostCore`.
public struct TranscriptView: View {
    let rows: TranscriptRows
    let isTurnActive: Bool
    /// The agent waits on the person (a question or a permission): flags the pill while scrolled up (#850).
    let hasPendingAsk: Bool
    let retry: (() -> Void)?
    let hasMore: Bool
    let isLoadingOlder: Bool
    /// Prepends older rows; true only if any were.
    let loadOlder: (@MainActor @Sendable () async -> Bool)?
    /// The agent's follow requests (each send from its surface: the transcript re-pins and scrolls to the bottom) and
    /// the pill's jump requests (ADR 0016). The caller's: this view is rebuilt per streamed publish and holds none.
    let requests: AgentSurfaceState
    /// Mirrors the table (same for every agent: the table sets it on its first update).
    @State private var jumpPill = JumpPillState.Mirror()
    @Environment(\.messageActionContext) private var messageActionContext
    /// How far the transcript runs under a top bar (#886: the Mac's tab bar and toolbar; #1262: the iOS nav bar): its
    /// first row starts below it.
    @State private var obscuredTop = 0.0
    /// How far the composer (the surface's bottom safe-area inset) covers the transcript (#1105): it scrolls behind it.
    @State private var obscuredBottom = 0.0
    /// Runs under the bottom safe-area inset (the agent surface's composer, #1105); elsewhere (Tasks detail) it ends there.
    let scrollsUnderBottom: Bool

    public init(
        rows: [TranscriptRow], isTurnActive: Bool, hasPendingAsk: Bool = false, retry: (() -> Void)?,
        hasMore: Bool = false, isLoadingOlder: Bool = false, loadOlder: (@MainActor @Sendable () async -> Bool)? = nil,
        state: AgentSurfaceState, scrollsUnderBottom: Bool = false
    ) {
        self.init(
            rows: TranscriptRows(rows), isTurnActive: isTurnActive, hasPendingAsk: hasPendingAsk, retry: retry, hasMore: hasMore, isLoadingOlder: isLoadingOlder,
            loadOlder: loadOlder, state: state, scrollsUnderBottom: scrollsUnderBottom
        )
    }

    /// `rows` from an `IncrementalTranscript` carry what changed since its previous output: the table compares only that.
    public init(
        rows: TranscriptRows, isTurnActive: Bool, hasPendingAsk: Bool = false, retry: (() -> Void)?,
        hasMore: Bool = false, isLoadingOlder: Bool = false, loadOlder: (@MainActor @Sendable () async -> Bool)? = nil,
        state: AgentSurfaceState, scrollsUnderBottom: Bool = false
    ) {
        self.scrollsUnderBottom = scrollsUnderBottom
        self.rows = rows
        self.isTurnActive = isTurnActive
        self.hasPendingAsk = hasPendingAsk
        self.retry = retry
        self.hasMore = hasMore
        self.isLoadingOlder = isLoadingOlder
        self.loadOlder = loadOlder
        requests = state
    }

    public var body: some View {
        container
            .overlay(alignment: .bottom) {
                if jumpPill.isAway {
                    JumpToLatestHost(
                        mirror: jumpPill, rows: rows, isTurnActive: isTurnActive, hasPendingAsk: hasPendingAsk
                    ) { [requests] in requests.jump() }
                }
            }
            // Reading stops with its row: when a rewind, a clear or a replaced page drops it, or the transcript goes away.
            // The ids are only worth computing while something is being read; reading `speakingRowID` here on purpose
            // (the transcript re-renders when reading starts or ends, which is cheap).
            .onChange(of: messageActionContext.reader?.speakingRowID == nil ? [] : rows.map(\.id)) { old, new in
                messageActionContext.reader?.rowsChanged(from: old, to: new)
            }
            .onDisappear { messageActionContext.reader?.stopIfReading(any: rows.map(\.id)) }
    }

    @ViewBuilder private var container: some View {
        #if os(macOS)
        TranscriptTable(
            rows: rows, isTurnActive: isTurnActive, retry: retry, showsLoadEarlier: hasMore, isLoadingOlder: isLoadingOlder,
            loadOlder: loadOlder, followRequest: requests.followRequest, jumpRequest: requests.jumpRequest,
            memory: requests.transcript, reveal: requests.reveal, obscuredTop: obscuredTop, obscuredBottom: obscuredBottom,
            jumpPill: $jumpPill
        )
        // On the table's scroll view only: the pill above is a sibling, so a query for `transcript` never matches it.
        .accessibilityIdentifier("transcript")
        // Scrolls under a top bar (#886): the bar's frost shows the transcript through it. Extends only when the table
        // meets the top edge (no banner above it); the inset it runs under becomes the table's top spacer. Likewise
        // under the composer (#1105, below).
        .ignoresSafeArea(.container, edges: scrollsUnderBottom ? [.top, .bottom] : .top)
        .onGeometryChange(for: Double.self) { Double($0.safeAreaInsets.top) } action: { obscuredTop = $0 }
        .onGeometryChange(for: Double.self) { [scrollsUnderBottom] proxy in scrollsUnderBottom ? Double(proxy.safeAreaInsets.bottom) : 0 } action: { obscuredBottom = $0 }
        #else
        // The id is the collection view's own (set by its coordinator): never on the representable (two matches).
        TranscriptCollection(
            rows: rows, isTurnActive: isTurnActive, retry: retry, showsLoadEarlier: hasMore, isLoadingOlder: isLoadingOlder,
            loadOlder: loadOlder, followRequest: requests.followRequest, jumpRequest: requests.jumpRequest,
            memory: requests.transcript, reveal: requests.reveal, obscuredTop: obscuredTop, obscuredBottom: obscuredBottom,
            jumpPill: $jumpPill
        )
        // Scrolls under the glass nav bar (#1262, as the Mac's under its top bar, #886): extends only when the view meets
        // the top edge; the inset it runs under becomes the top spacer. Scrolls behind the glass composer (#1105, the
        // surface's bottom safe-area inset), the home indicator and the keyboard: the inset it runs under (all of them)
        // becomes the bottom spacer. Ignoring the container alone at the bottom, the frame stopped at the keyboard while
        // the reported inset still counted it (the keyboard counted twice).
        .ignoresSafeArea(.container, edges: .top)
        .ignoresSafeArea(.all, edges: scrollsUnderBottom ? .bottom : [])
        .onGeometryChange(for: Double.self) { Double($0.safeAreaInsets.top) } action: { obscuredTop = $0 }
        .onGeometryChange(for: Double.self) { [scrollsUnderBottom] proxy in scrollsUnderBottom ? Double(proxy.safeAreaInsets.bottom) : 0 } action: { obscuredBottom = $0 }
        #endif
    }
}

struct TranscriptRowView: View {
    let row: TranscriptRow
    let retry: (() -> Void)?
    @Environment(\.messageActionsEnabled) private var messageActionsEnabled
    @Environment(\.pendingQuestionHost) private var pendingQuestionHost

    var body: some View {
        if messageActionsEnabled, let target = MessageTarget(row: row) {
            // A prompt's and a queued prompt's toolbar sits under its right-aligned bubble, a reply's at the leading edge
            // (`MessageStripPlacement`).
            MessageChrome(target: target) { rowContent }
        } else {
            rowContent
        }
    }

    @ViewBuilder private var rowContent: some View {
        switch row {
        case .prompt(let message):
            // Only the person's own (top-level) prompts are bubbles; a subagent's task prompt (nested, or with its parent
            // call) is secondary Markdown.
            if messageActionsEnabled, message.parentToolUseID == nil { PromptBlock(message: message) } else { SubagentPrompt(message: message) }
        case .text(let id, let text, let streaming, _, _): MarkdownBlock(text: text, isStreaming: streaming, fileRow: id)
        case .thinking(let id, let text, let streaming):
            ThinkingLine(text: text, isStreaming: streaming, id: id)
        case .tool(let tool):
            if ToolSummary.isSubagent(tool.name) {
                SubagentBlock(tool: tool)
            } else if let record = QuestionRecord.make(for: tool) {
                QuestionRecordBlock(tool: tool, record: record)
            } else {
                ToolLine(tool: tool)
            }
        case .toolGroup(let group):
            // Its steps one per line: both apps' transcripts draw groups (`ToolLayout.group`, #846, #847), not this view.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group.members) { member in
                    switch member {
                    case .tool(let tool) where ToolSummary.isSubagent(tool.name): SubagentBlock(tool: tool)
                    case .tool(let tool): ToolLine(tool: tool)
                    case .thought(let id, let text, let streaming):
                        ThinkingLine(text: text, isStreaming: streaming, id: id, showsTile: false)
                    }
                }
            }
        case .turn(_, let result, let at): TurnFooter(result: result, at: at)
        // Both transcripts draw it (`TurnFoldLayout`).
        case .turnFold: EmptyView()
        case .exit(_, let exit): ExitRow(exit: exit, retry: retry)
        case .agentExit(let exit): ExitRow(exit: exit, retry: retry)
        case .notice(_, let value):
            RawJSONTile(value: value, caption: "Unrecognized output")
        case .agentNotice(_, let notice): AgentNoticeRow(notice: notice)
        case .queued(let prompt, let paused): QueuedPromptView(prompt: prompt, paused: paused, rowID: row.id)
        case .sending(let message): PromptBlock(message: message).opacity(QueuedPromptView.opacity)
        case .activity(let activity): TurnActivityRow(activity: activity)
        // Both transcripts draw it (`TodoCardLayout`); a subagent's rows never hold one.
        case .todos: EmptyView()
        case .pendingQuestion(let pending):
            if let pendingQuestionHost { PendingQuestionRow(pending: pending, host: pendingQuestionHost) }
        }
    }
}
