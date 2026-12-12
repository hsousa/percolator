import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One task: a back button and facts, then a subagent's live transcript or a command's output tail.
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
    @State private var showsPrompt = false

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
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let detail = row.detail { Text(verbatim: detail).font(.callout) }
            if let usage = row.usage { Text(verbatim: usage).font(.caption).foregroundStyle(.secondary) }
            if let prompt = task.prompt {
                DisclosureSection(isExpanded: $showsPrompt, accessibilityID: "task-prompt") {
                    ScrollView {
                        Text(verbatim: prompt).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                } label: { Text("Prompt", bundle: .module).font(.caption) }
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        if let toolUseID = task.toolUseID {
            TranscriptView(
                rows: subagentRows(toolUseID),
                isTurnActive: task.isRunning, retry: nil, hasMore: session.hasMore, isLoadingOlder: session.isLoadingOlder,
                loadOlder: { [session] in await session.loadOlder() }, state: transcriptRequests
            )
        } else {
            ContentUnavailableView { Text("No transcript", bundle: .module) }
                .emptyStateFill()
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
            case .output(let text), .result(let text):
                ScrollView {
                    Text(verbatim: text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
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
        // Polls while the command runs and once more after it ended; restarts when the task or its running state changes.
        .task(id: "\(task.key)|\(task.isRunning)|\(retries)") {
            await model.pollOutput(of: task.key, tasks: { session.tasks }, fetch: { id, offset in try await session.taskOutput(id, offset: offset) })
        }
    }
}
