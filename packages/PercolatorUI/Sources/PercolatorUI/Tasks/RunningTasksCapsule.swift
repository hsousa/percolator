import SwiftUI

/// What a sidebar row says about its session's running tasks. Pure; nil when none run.
public struct RunningTasksPresentation: Equatable, Sendable {
    public let text: String
    public let symbol = "square.stack.3d.up"
    public let label: String

    public init?(count: Int) {
        guard count > 0 else { return nil }
        text = String(count)
        label = count == 1
            ? String(localized: "1 running task", bundle: #bundle)
            : String(localized: "\(count) running tasks", bundle: #bundle)
    }
}

/// The capsule a sidebar row shows while its session runs tasks. A label, not a button. Inside a row that combines its
/// children (the sidebar row), its label joins the row's accessibility label and its identifier is not exposed.
struct RunningTasksCapsule: View {
    let presentation: RunningTasksPresentation

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: presentation.symbol)
            Text(verbatim: presentation.text).monospacedDigit()
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, 1)
        .background(Color.accentColor.opacity(0.15), in: .capsule)
        .foregroundStyle(Color.accentColor)
        .help(presentation.label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.label)
        .accessibilityIdentifier("session-running-tasks")
    }
}
