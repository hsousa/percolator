import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Tasks tab: Running and Finished sections, or the selected task's detail. Selection, cleared rows and output live in the
/// window's `TasksModel`; the tasks and the Stop request come from the agent's shared `AgentSession`.
public struct TasksView: View {
    let session: AgentSession
    let model: TasksModel
    let providerName: String

    /// `providerName` is the agent's provider (`ProviderDisplay.name`), said in the empty state.
    public init(session: AgentSession, model: TasksModel, providerName: String = ProviderDisplay.claudeName) {
        self.session = session
        self.providerName = providerName
        self.model = model
    }

    public var body: some View {
        let tasks = session.tasks
        Group {
            if let selected = model.selectedTask(in: tasks) {
                TaskDetailView(task: selected, session: session, model: model)
            } else {
                list(tasks)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A selected task that left the list is dropped, so it does not reopen if it comes back.
        .onChange(of: tasks.map(\.key)) { model.dropSelectionIfGone(in: session.tasks) }
    }

    @ViewBuilder private func list(_ tasks: [AgentTask]) -> some View {
        let groups = model.groups(for: tasks)
        if groups.isEmpty {
            ContentUnavailableView {
                Label { Text("No background tasks", bundle: .module) } icon: { Image(systemName: "list.bullet.rectangle") }
            } description: {
                Text("Subagents and commands \(providerName) runs in the background appear here.", bundle: .module)
            }
            .emptyStateFill()
            .accessibilityIdentifier("tasks-empty")
        } else {
            List {
                if !groups.running.isEmpty {
                    Section {
                        ForEach(groups.running, id: \.key) { TaskRow(task: $0, session: session, model: model) }
                    } header: {
                        Text("Running", bundle: .module)
                    }
                }
                if !groups.finished.isEmpty {
                    Section {
                        ForEach(groups.finished, id: \.key) { TaskRow(task: $0, session: session, model: model) }
                    } header: {
                        HStack {
                            Text("Finished", bundle: .module)
                            Spacer()
                            Button { model.clearFinished(in: tasks) } label: { Text("Clear finished", bundle: .module) }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("tasks-clear")
                        }
                    }
                }
            }
            .accessibilityIdentifier("tasks-list")
        }
    }
}

/// One row: icon, title, secondary line, usage, duration or status, and Stop while running.
struct TaskRow: View {
    let task: AgentTask
    let session: AgentSession
    let model: TasksModel

    var body: some View {
        HStack(spacing: Spacing.m) {
            Button { model.select(task.key) } label: {
                TimelineView(.periodic(from: .now, by: task.isRunning ? 1 : 3600)) { context in
                    label(TaskRowPresentation(task: task, now: context.date))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("task-row-\(task.id)")
            if task.isRunning {
                StopTaskButton(task: task, session: session)
            }
        }
    }

    private func label(_ row: TaskRowPresentation) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: row.symbol).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: row.title).lineLimit(1)
                if let detail = row.detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: Spacing.m)
            if let usage = row.usage { Text(verbatim: usage).font(.caption).foregroundStyle(.secondary) }
            Text(verbatim: task.isRunning ? row.duration : "\(row.status) · \(row.duration)")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// Stop for a running task; disabled and reading "Stopping…" from the request until the daemon reports the task ended.
struct StopTaskButton: View {
    let task: AgentTask
    let session: AgentSession

    var body: some View {
        let stopping = session.stoppingTasks.contains(task.key)
        Button { Task { await session.stopTask(task.key) } } label: {
            if stopping { Text("Stopping…", bundle: .module) } else { Text("Stop", bundle: .module) }
        }
        .disabled(stopping)
        .accessibilityIdentifier("task-stop-\(task.id)")
    }
}
