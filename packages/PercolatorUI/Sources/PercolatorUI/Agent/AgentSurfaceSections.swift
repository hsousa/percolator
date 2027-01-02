import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Everything `AgentSurfaceView`'s own body reads from its session (#638): values a streamed chunk never changes, so a
/// publish re-runs only the transcript section below (rows and task card), never the composer or the status bar.
struct AgentSurfaceFacts {
    let phase: AgentSession.Phase
    /// The conversation has items, or a prompt is being sent to it.
    let hasItems: Bool
    let pendingRequests: [PermissionRequest]

    @MainActor init(session: AgentSession) {
        phase = session.phase
        hasItems = session.hasItems || session.sending != nil
        pendingRequests = session.pendingRequests
    }
}

/// The transcript of an agent surface: the one part that reads `session.conversation` and re-runs per publish (#638).
struct AgentTranscriptSection: View {
    let session: AgentSession
    let activity: AgentActivity
    let providerBlock: ProviderBlock?
    /// The agent's follow and jump requests, read by the transcript only: a send re-runs this section, not the surface.
    let state: AgentSurfaceState
    let queue: QueueActions
    let fork: ForkAction?
    let linkPreviewer: LinkPreviewer?
    /// What the pending question rows need (#939).
    let pendingQuestionHost: PendingQuestionHost
    /// This session's pending spawn plan (#941, #1069), rows on the Mac.
    var spawnApprovals: [PendingSpawnPlan] = []
    /// The projects this session's agents ask for (#1732).
    var projectRequests: [PendingProjectRequest] = []
    /// The merge queue's approval this session's submission asks for (#1592).
    var mergeConsent: PendingMergeConsent?
    /// The session's agent jobs in the build/test queue (#1073, #1140), read here: a queue push re-runs only this section.
    /// Each shown on its call (#1100, #1101, `ToolJobInsertion`).
    var slot: (@MainActor () -> [SlotStatus])?
    /// Bumped while `slot` has a job, so its ages tick.
    @State private var slotTick = 0
    /// The transcript's rows, rebuilt per publish only where the conversation changed (#628).
    @State private var transcript = IncrementalTranscript(showingActivity: true, groupingToolCalls: true)
    /// The task card (#363): its place from the conversation, re-scanned only when a publish touched a todo call
    /// (`IncrementalTodos`, #638), spliced into the rows keeping their change hint.
    @State private var todos = IncrementalTodos()
    @State private var todoCard = TodoCardInsertion()
    /// Pending questions as the last rows (#939, Mac), their calls hidden meanwhile.
    @State private var pendingQuestions = PendingQuestionInsertion()
    /// The person's answers on the calls they answered (#941).
    @State private var decisionMarks = DecisionMarkInsertion()
    /// The slot job on its call (#1100).
    @State private var toolJobs = ToolJobInsertion()

    var body: some View {
        let statuses = slot?() ?? []
        _ = slotTick
        let now = Date.now
        return TranscriptView(
            rows: pendingQuestions.rows(
                toolJobs.rows(
                    decisionMarks.rows(
                        todoCard.rows(
                            transcript.rows(for: session, activity: activity), placement: todos.placement(for: session),
                            isTurnActive: activity.isTurnActive
                        ),
                        marks: session.decisions.tools
                    ),
                    jobs: statuses.map { ToolJob($0, now: now) }, isTurnActive: activity.isTurnActive
                ),
                pending: session.pendingRequests,
                spawns: spawnApprovals, projects: projectRequests, merge: mergeConsent,
                isTurnActive: activity.isTurnActive
            ),
            isTurnActive: activity.isTurnActive,
            hasPendingAsk: !session.pendingRequests.isEmpty || !spawnApprovals.isEmpty || projectRequests.contains(where: \.request.isPending)
                || mergeConsent != nil,
            retry: providerBlock == nil ? retry : nil,
            hasMore: session.hasMore,
            isLoadingOlder: session.isLoadingOlder,
            loadOlder: { [session] in await session.loadOlder() },
            state: state,
            // Behind the glass composer (#1105).
            scrollsUnderBottom: true
        )
        .transformEnvironment(\.messageActionContext) { [queue, fork] context in
            context.queue = queue
            context.fork = fork
        }
        .overlay { LinkHoverBubbleLayer(hover: linkPreviewer?.hover) }
        // A jump from the palette (#871): left asked for when the surface leaves the agent, run again on return.
        .task(id: state.jumpToRow?.id) { [session, state] in
            guard let jump = state.jumpToRow else { return }
            state.finishJump(jump.id, await TranscriptJump.run(jump.target, in: session))
        }
        .task(id: !statuses.isEmpty) {
            guard !statuses.isEmpty else { return }
            await SlotNoteTicker.run { slotTick &+= 1 }
        }
        .environment(\.pendingQuestionHost, pendingQuestionHost)
        .environment(\.transcriptFoldsTurns, true)
        .environment(\.transcriptFillsView, session.phase == .live)
        .environment(\.loadToolResults) { [session] ids, retrying in session.loadToolResults(ids, retrying: retrying) }
        .environment(\.transcriptCutTurn, session.conversation.cutTurn)
        .environment(\.transcriptTurnStartedAt, activity.turnStartedAt)
        .environment(\.transcriptCatchesUp, session.isCatchingUp)
        .environment(\.taskKeysByToolUse, Dictionary(
            session.tasks.compactMap { task in task.toolUseID.map { ($0, task.key) } }, uniquingKeysWith: { _, newer in newer }
        ))
    }

    private var retry: (() -> Void)? {
        guard let prompt = AgentSurfaceRules.retryPrompt(in: session.conversation) else { return nil }
        return { [session, state] in
            // A send from here: the transcript re-pins.
            state.follow()
            Task { await session.send(prompt.text, attachments: prompt.attachments) }
        }
    }
}

/// Calls `tick` every `interval` until cancelled: the queue note's ages are minutes, formatted when the rows are built.
enum SlotNoteTicker {
    static let interval = Duration.seconds(30)

    @MainActor static func run(clock: any Clock<Duration> = ContinuousClock(), tick: () -> Void) async {
        while !Task.isCancelled {
            do { try await clock.sleep(for: interval) } catch { return }
            tick()
        }
    }
}
