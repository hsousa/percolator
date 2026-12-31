import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One task: a back button and facts, then a subagent's live transcript (its prompt first) or a command's output tail.
struct TaskDetailView: View {
    let task: AgentTask
    let session: AgentSession
    let model: TasksModel
    /// Bumped by Retry: a finished task's output is read once, so a failed read restarts the poll only on request.
    @State private var retries = 0
    /// The conversation's rows, kept up to date per publish; the subagent's are read from them (#628).
    @State private var transcript = IncrementalTranscript(markingForkPoints: false, groupingToolCalls: true)
    /// The subagent transcript's own requests (only its Jump to latest pill writes them): they go with this detail view.
    @State private var transcriptRequests = AgentSurfaceState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if task.kind == .subagent { subagentBody } else { commandBody }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-detail")
    }

    private var header: some View {
        HStack(spacing: Spacing.m) {
            Button { model.select(nil) } label: { Label { Text("Tasks", bundle: .module) } icon: { Image(systemName: "chevron.left") } }
                .accessibilityIdentifier("task-back")
            TimelineView(.periodic(from: .now, by: task.isRunning ? 1 : 3600)) { context in
                let row = TaskRowPresentation(task: task, now: context.date)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: row.title).font(.headline).lineLimit(1)
                    Text(verbatim: "\(row.status) · \(row.duration)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            if task.isRunning { StopTaskButton(task: task, session: session) }
        }
        .padding(Spacing.l)
    }

    @ViewBuilder private var subagentBody: some View {
        let row = TaskRowPresentation(task: task, now: .now)
        if row.detail != nil || row.usage != nil {
            VStack(alignment: .leading, spacing: Spacing.s) {
                if let detail = row.detail { Text(verbatim: detail).font(.callout) }
                if let usage = row.usage { Text(verbatim: usage).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
        }
        if let toolUseID = task.toolUseID {
            subagentTranscript(toolUseID)
                // A long run can leave the call above the loaded window while its turns are in it (#1279): older pages
                // load until the call is in, so its rows hang under it.
                .task(id: toolUseID) { [session, model] in
                    _ = await model.loadCall(
                        isLoaded: { TasksModel.holdsCall(toolUseID, in: session.conversation) }, hasMore: { session.hasMore },
                        loadOlder: { await session.loadOlder() }
                    )
                }
        } else {
            ContentUnavailableView { Text("No transcript", bundle: .module) }
                .emptyStateFill()
        }
    }

    /// The prompt as the transcript's first row, then the subagent's turns (#1279).
    @ViewBuilder private func subagentTranscript(_ toolUseID: String) -> some View {
        switch SubagentTranscriptPresentation.body(task: task, children: subagentRows(toolUseID)) {
        case .transcript(let rows):
            TranscriptView(
                rows: rows, isTurnActive: task.isRunning, retry: nil, hasMore: session.hasMore, isLoadingOlder: session.isLoadingOlder,
                loadOlder: { [session] in await session.loadOlder() }, state: transcriptRequests
            )
            .environment(\.loadToolResults) { [session] ids, retrying in session.loadToolResults(ids, retrying: retrying) }
        case .waiting(let prompt):
            noTranscript(prompt: prompt, waiting: true)
        case .empty(let prompt):
            noTranscript(prompt: prompt, waiting: false)
        }
    }

    /// No turns yet: the prompt (scrolling when long), then why the transcript is empty.
    private func noTranscript(prompt: UserMessage?, waiting: Bool) -> some View {
        VStack(spacing: 0) {
            if let prompt {
                ScrollView {
                    SubagentPrompt(message: prompt)
                        .padding(Spacing.l)
                        .contentColumn()
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            ContentUnavailableView {
                waiting ? Text("No transcript yet", bundle: .module) : Text("No transcript", bundle: .module)
            }
            .emptyStateFill()
            .accessibilityIdentifier(waiting ? "task-transcript-waiting" : "task-transcript-empty")
        }
    }

    private func subagentRows(_ toolUseID: String) -> [TranscriptRow] {
        _ = transcript.rows(for: session, activity: Self.transcriptActivity(task))
        return transcript.subagentRows(toolUseID: toolUseID)
    }

    /// The command's Bash call result, shown when the daemon has no output file for it (a foreground call, or a background
    /// one whose file is gone, #1108).
    private var toolResult: ToolResult? {
        task.toolUseID.flatMap { session.conversation.toolResults[$0] }
    }

    private func loadResult(retrying: Bool = false) {
        guard let id = task.toolUseID else { return }
        session.loadToolResults([id], retrying: retrying)
    }

    /// A running task's calls run, whatever the session's turn does; a finished one's without a result are abandoned.
    static func transcriptActivity(_ task: AgentTask) -> AgentActivity { AgentActivity(isTurnActive: task.isRunning) }

    @ViewBuilder private var commandBody: some View {
        let output = model.output
        VStack(alignment: .leading, spacing: Spacing.s) {
            if output.headOmitted {
                Text("Earlier output is not shown.", bundle: .module).font(.caption).foregroundStyle(.secondary)
            }
            if let error = output.error {
                HStack(spacing: Spacing.m) {
                    Text(verbatim: error).font(.caption).foregroundStyle(.red).lineLimit(3)
                    // A finished task's output is not polled again, so a failed read needs the person's nudge.
                    if TaskOutputPresentation.showsRetry(error: output.error, isRunning: task.isRunning) {
                        Button { retries += 1 } label: { Text("Retry", bundle: .module) }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .accessibilityIdentifier("task-output-retry")
                    }
                }
            }
            switch TaskOutputPresentation.body(isRunning: task.isRunning, output: output, result: toolResult) {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .resultFailed:
                ContentUnavailableView {
                    Text("Couldn't load the output.", bundle: .module)
                } actions: {
                    Button { loadResult(retrying: true) } label: { Text("Retry", bundle: .module) }
                        .accessibilityIdentifier("task-result-retry")
                }
                .emptyStateFill()
            case .resultGone:
                ContentUnavailableView { Text("This output is no longer stored.", bundle: .module) }
                    .emptyStateFill()
            case .output(let text), .result(let text):
                ScrollView {
                    Text(verbatim: text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Opens at, and follows, the newest lines; output shorter than the pane stays at the top.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .accessibilityIdentifier("task-output")
            case .waiting:
                ContentUnavailableView { Text("No output yet", bundle: .module) }
                    .emptyStateFill()
                    .accessibilityIdentifier("task-output-waiting")
            case .empty:
                ContentUnavailableView { Text("No output", bundle: .module) }
                    .emptyStateFill()
                    .accessibilityIdentifier("task-output-empty")
            }
        }
        .padding(Spacing.l)
        // The result stands in for a missing output file: fetched when the window left it out (#1704).
        .onChange(of: TaskOutputPresentation.needsResult(isRunning: task.isRunning, output: output, result: toolResult), initial: true) { _, needs in
            if needs { loadResult() }
        }
        // Polls while the command runs and once more after it ended; restarts when the task or its running state changes.
        .task(id: "\(task.key)|\(task.isRunning)|\(retries)") {
            await model.pollOutput(of: task.key, tasks: { session.tasks }, fetch: { id, offset in try await session.taskOutput(id, offset: offset) })
        }
    }
}
