import SwiftUI

/// The agent's todo list: collapsible, above the composer. Hidden when there are none.
struct TodoStrip: View {
    let items: [TodoItem]
    /// The background-tasks pill, at the right of the header (alone on a row when the agent has no todos).
    var chip: TasksChipModel?
    var onOpenTasks: (() -> Void)?
    @State private var expanded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if items.isEmpty {
            if let chip, let onOpenTasks {
                HStack {
                    Spacer()
                    TasksChip(model: chip, action: onOpenTasks)
                }
                .padding(.horizontal, AgentSurfaceRules.blockInset)
            }
        } else {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack {
                    Button {
                        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: Spacing.s) {
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                            let done = items.filter { $0.status == .completed }.count
                            Text("\(done) of \(items.count) tasks done", bundle: .module).font(.caption).monospacedDigit()
                        }
                        .foregroundStyle(.secondary).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("todo-strip")
                    .accessibilityValue(Text(verbatim: expanded ? "expanded" : "collapsed"))
                    Spacer()
                    if let chip, let onOpenTasks { TasksChip(model: chip, action: onOpenTasks) }
                }
                if expanded {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            Label {
                                Text(verbatim: item.status == .inProgress ? item.activeForm : item.content)
                                    .strikethrough(item.status == .completed).foregroundStyle(item.status == .completed ? .secondary : .primary)
                            } icon: {
                                // One box for every state: the spinner is smaller than the symbols and would shift the text.
                                icon(item.status).frame(width: 16, height: 16)
                            }
                            .font(.callout)
                            .accessibilityIdentifier("todo-row-\(index)")
                        }
                    }
                    .padding(.leading, Spacing.xl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, AgentSurfaceRules.blockInset)
        }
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
