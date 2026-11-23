import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Everything `AgentSurfaceView`'s own body reads from its session (#638): values a streamed chunk never changes, so a
/// publish re-runs only the sections below (transcript, todo strip), never the composer or the status bar.
struct AgentSurfaceFacts {
    let phase: AgentSession.Phase
    let hasItems: Bool
    let pendingRequests: [PermissionRequest]

    @MainActor init(session: AgentSession) {
        phase = session.phase
        hasItems = session.hasItems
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
    /// The transcript's rows, rebuilt per publish only where the conversation changed (#628).
    @State private var transcript = IncrementalTranscript(showingActivity: true, groupingToolCalls: IncrementalTranscript.groupsToolCallsHere)

    var body: some View {
        TranscriptView(
            rows: transcript.rows(for: session, activity: activity),
            isTurnActive: activity.isTurnActive,
            hasPendingAsk: !session.pendingRequests.isEmpty,
            retry: AgentSurfaceRules.canRetry(mode: activity.mode, block: providerBlock) ? retry : nil,
            hasMore: session.hasMore,
            isLoadingOlder: session.isLoadingOlder,
            loadOlder: { [session] in await session.loadOlder() },
            state: state
        )
        .transformEnvironment(\.messageActionContext) { [queue, fork] context in
            context.queue = queue
            context.fork = fork
        }
        .overlay { LinkHoverBubbleLayer(hover: linkPreviewer?.hover) }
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

/// The todo strip and tasks chip: the todo list comes from the conversation, re-scanned only when a publish touched a
/// todo call (`IncrementalTodos`, #638); the chip reads `session.tasks`.
struct AgentTodoSection: View {
    let session: AgentSession
    let provider: ProviderInfo?
    let onOpenTasks: ((String?) -> Void)?
    @State private var todos = IncrementalTodos()

    var body: some View {
        TodoStrip(
            items: todos.todos(for: session),
            chip: TasksGating.gated(TasksChipModel(tasks: session.tasks), provider: provider),
            onOpenTasks: TasksGating.gated(onOpenTasks.map { open in { open(nil) } }, provider: provider)
        )
        // A throwaway per-agent leaf (ADR 0016): its expansion is the agent's.
        .id(session.agentID)
        .contentColumn()
    }
}
