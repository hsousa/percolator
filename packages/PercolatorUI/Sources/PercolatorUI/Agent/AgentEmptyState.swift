import SwiftUI

/// What an agent with no messages shows in place of the transcript: an invitation to type the first prompt.
struct AgentEmptyState: View {
    /// Never invites typing where the composer has no field (iOS until #437).
    static func message(hasField: Bool) -> String {
        hasField
            ? String(localized: "Message the agent below to give it its first task.", bundle: #bundle)
            : String(localized: "Give it its first task from Percolator on your Mac.", bundle: #bundle)
    }

    var body: some View {
        ContentUnavailableView {
            Label { Text("Start a conversation", bundle: .module) } icon: { Image(systemName: "sparkles") }
        } description: {
            Text(Self.message(hasField: Composer.hasField))
        }
        .contentColumn(ContentWidth.statePanel)
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("agent-empty-state")
    }
}
