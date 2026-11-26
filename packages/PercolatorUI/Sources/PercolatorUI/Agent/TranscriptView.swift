import PercolatorProtocol
import SwiftUI

/// The document-style transcript: follows its newest output while pinned (`TranscriptPin`), keeps the reading position
/// otherwise, and shows a Latest pill while not pinned. On macOS the rows live in a table that measures only
/// what shows (`TranscriptTable`).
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
    #if os(macOS)
    /// How far the table runs under a top bar (#886: the tab strip, the toolbar): its first row starts below it.
    @State private var obscuredTop = 0.0
    #else
    @Environment(\.transcriptFiles) private var files
    #if !os(macOS)
    @Environment(\.linkPreviewer) private var linkPreviewer
    #endif
    #endif

    public init(
        rows: [TranscriptRow], isTurnActive: Bool, hasPendingAsk: Bool = false, retry: (() -> Void)?,
        hasMore: Bool = false, isLoadingOlder: Bool = false, loadOlder: (@MainActor @Sendable () async -> Bool)? = nil,
        state: AgentSurfaceState
    ) {
        self.init(
            rows: TranscriptRows(rows), isTurnActive: isTurnActive, hasPendingAsk: hasPendingAsk, retry: retry, hasMore: hasMore, isLoadingOlder: isLoadingOlder,
            loadOlder: loadOlder, state: state
        )
    }

    /// `rows` from an `IncrementalTranscript` carry what changed since its previous output: the table compares only that.
    public init(
        rows: TranscriptRows, isTurnActive: Bool, hasPendingAsk: Bool = false, retry: (() -> Void)?,
        hasMore: Bool = false, isLoadingOlder: Bool = false, loadOlder: (@MainActor @Sendable () async -> Bool)? = nil,
        state: AgentSurfaceState
    ) {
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
            memory: requests.transcript, reveal: requests.reveal, obscuredTop: obscuredTop, jumpPill: $jumpPill
        )
        // On the table's scroll view only: the pill above is a sibling, so a query for `transcript` never matches it.
        .accessibilityIdentifier("transcript")
        // Scrolls under a top bar (#886): the bar's frost shows the transcript through it. Extends only when the table
        // meets the top edge (no banner above it); the inset it runs under becomes the table's top spacer.
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: Double.self) { Double($0.safeAreaInsets.top) } action: { obscuredTop = $0 }
        #else
        // A platform host (`UICollectionView`) comes with the iOS app; until then a plain stack, which drops Load
        // earlier, follow and jump requests (it only starts at the bottom) and the Jump to latest pill.
        ScrollView {
            // Each row's own insets, as the Mac table's cells have them (#660: one-liners closer together).
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    TranscriptRowView(row: row, retry: retry).id(row.id)
                        .padding(.vertical, TranscriptRowInsets.vertical(for: .row(row)))
                        // Nothing reaches the system's open unasked (`LinkClickRoute`).
                        .linkPreviews(linkPreviewer, files: files, item: row.id)
                }
            }
            .environment(\.messageActionsEnabled, true)
            .environment(\.capsProseWidth, true)
            // No table measures these rows: a reply parses as it shows, as before #629 (the UIKit twin gets the pending path).
            .environment(\.markdownParsesOnMiss, true)
            .agentBlockInset()
            .padding(.vertical, Spacing.xl)
            .contentColumn(alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .accessibilityIdentifier("transcript")
        // Finished replies parsed ahead (#556) each time their number changes (a reply finishes, a page loads), not
        // per streamed chunk; texts already cached cost a lookup.
        .task(id: MarkdownPrewarm.finishedCount(rows)) {
            MarkdownPrewarm.schedule(MarkdownPrewarm.texts(rows), linkingFiles: files != nil)
        }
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
            // Only the person's own (top-level) prompts are bubbles; a subagent's task prompt is plain text.
            if messageActionsEnabled { PromptBlock(message: message) } else { SubagentPrompt(message: message) }
        case .text(let id, let text, let streaming, _, _): MarkdownBlock(text: text, isStreaming: streaming, fileRow: id)
        case .thinking(let id, let text, let streaming): ThinkingLine(text: text, isStreaming: streaming, id: id)
        case .tool(let tool):
            if ToolSummary.isSubagent(tool.name) {
                SubagentBlock(tool: tool)
            } else if let record = QuestionRecord.make(for: tool) {
                QuestionRecordBlock(tool: tool, record: record)
            } else {
                ToolLine(tool: tool)
            }
        case .toolGroup(let group):
            // Its calls one per line until #847's sheet; the Mac draws groups itself (#846), iOS groups no calls before then.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group.tools) { ToolLine(tool: $0) }
            }
        case .turn(_, let result, let limit, let at): TurnFooter(result: result, limit: limit, at: at)
        case .exit(_, let exit): ExitRow(exit: exit, retry: retry)
        case .agentExit(let exit): ExitRow(exit: exit, retry: retry)
        case .notice(_, let value):
            RawJSONTile(value: value, caption: "Unrecognized output")
        case .agentNotice(_, let notice): AgentNoticeRow(notice: notice)
        case .queued(let prompt, let paused): QueuedPromptView(prompt: prompt, paused: paused, rowID: row.id)
        case .sending(let message): PromptBlock(message: message).opacity(QueuedPromptView.opacity)
        case .activity(let activity): TurnActivityRow(activity: activity)
        // The Mac draws it (`TodoCardLayout`); the iOS card is #926.
        case .todos: EmptyView()
        case .pendingQuestion(let pending):
            if let pendingQuestionHost { PendingQuestionRow(pending: pending, host: pendingQuestionHost) }
        }
    }
}
