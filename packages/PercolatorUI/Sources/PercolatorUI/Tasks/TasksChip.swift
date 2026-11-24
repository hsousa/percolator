import PercolatorProtocol
import SwiftUI

/// "2 running ›" / "View tasks ›": what the agent view says about background tasks. Nil when the agent never had one.
public struct TasksChipModel: Equatable, Sendable {
    public let running: Int
    public let label: String
    /// The narrow bar's text (#937): "2 ›", the task count; "View tasks ›" is already short.
    public let shortLabel: String

    public init?(tasks: [AgentTask]) {
        guard !tasks.isEmpty else { return nil }
        running = tasks.filter(\.isRunning).count
        shortLabel = running > 0 ? "\(running) ›" : String(localized: "View tasks ›", bundle: #bundle)
        label = running > 0 ? String(localized: "\(running) running ›", bundle: #bundle) : String(localized: "View tasks ›", bundle: #bundle)
    }
}

struct TasksChip: View {
    let model: TasksChipModel
    let action: () -> Void
    /// Only the count (`2 ›`), the full text spoken (#937).
    var compact = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: compact ? model.shortLabel : model.label).font(.caption.weight(.medium)).monospacedDigit()
                .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.xs)
                .background(model.running > 0 ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .foregroundStyle(model.running > 0 ? Color.accentColor : Color.secondary)
        .accessibilityLabel(Text(verbatim: model.label))
        .accessibilityIdentifier("tasks-chip")
    }
}
