import PercolatorProtocol
import SwiftUI

/// "2 running ›" / "View tasks ›": what the agent view says about background tasks. Nil when the agent never had one.
public struct TasksChipModel: Equatable, Sendable {
    public let running: Int
    public let label: String

    public init?(tasks: [AgentTask]) {
        guard !tasks.isEmpty else { return nil }
        running = tasks.filter(\.isRunning).count
        label = running > 0 ? String(localized: "\(running) running ›", bundle: #bundle) : String(localized: "View tasks ›", bundle: #bundle)
    }
}

struct TasksChip: View {
    let model: TasksChipModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: model.label).font(.caption.weight(.medium)).monospacedDigit()
                .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.xs)
                .background(model.running > 0 ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.running > 0 ? Color.accentColor : Color.secondary)
        .accessibilityIdentifier("tasks-chip")
    }
}
