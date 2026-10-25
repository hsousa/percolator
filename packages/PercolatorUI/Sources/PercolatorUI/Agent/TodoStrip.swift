import SwiftUI

/// The agent's todo list: collapsible, above the composer. Hidden when there are none.
struct TodoStrip: View {
    let items: [TodoItem]
    @State private var expanded = true

    var body: some View {
        if !items.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        Label {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: item.status == .inProgress ? item.activeForm : item.content)
                                    .strikethrough(item.status == .completed).foregroundStyle(item.status == .completed ? .secondary : .primary)
                                if item.runningWork > 0 {
                                    Text(verbatim: Self.runningCaption(item.runningWork)).font(.caption).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("todo-running-\(index)")
                                }
                            }
                        } icon: {
                            // One box for every state: the spinner is smaller than the symbols and would shift the text.
                            icon(item.status).frame(width: 16, height: 16)
                        }
                        .font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                let done = items.filter { $0.status == .completed }.count
                Text("\(done) of \(items.count) tasks done", bundle: .module).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("todo-strip")
            }
            .padding(.horizontal, AgentSurfaceRules.blockInset)
        }
    }

    /// The sub-line under an item with subagents running.
    nonisolated static func runningCaption(_ count: Int) -> String {
        count == 1 ? String(localized: "1 running task", bundle: #bundle) : String(localized: "\(count) running tasks", bundle: #bundle)
    }

    @ViewBuilder private func icon(_ status: TodoItem.Status) -> some View {
        switch status {
        case .pending: Image(systemName: "circle")
        // A live spinner, so work in progress reads as running.
        case .inProgress: ProgressView().controlSize(.mini).accessibilityLabel(Text("In progress", bundle: .module))
        case .completed: Image(systemName: "checkmark.circle.fill")
        }
    }
}
