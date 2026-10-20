import SwiftUI

/// The agent's todo list: collapsible, above the composer. Hidden when there are none.
struct TodoStrip: View {
    let items: [TodoItem]
    @State private var expanded = true

    var body: some View {
        if !items.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        Label {
                            Text(verbatim: item.status == .inProgress ? item.activeForm : item.content)
                                .strikethrough(item.status == .completed).foregroundStyle(item.status == .completed ? .secondary : .primary)
                        } icon: {
                            Image(systemName: symbol(item.status))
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
            .padding(.horizontal, Spacing.xxl)
        }
    }

    private func symbol(_ status: TodoItem.Status) -> String {
        switch status {
        case .pending: "circle"
        case .inProgress: "circle.dotted"
        case .completed: "checkmark.circle.fill"
        }
    }
}
