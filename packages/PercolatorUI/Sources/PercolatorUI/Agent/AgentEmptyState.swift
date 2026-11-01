import SwiftUI

/// What an agent with no messages shows in place of the transcript: an invitation to type the first prompt.
struct AgentEmptyState: View {
    var body: some View {
        ContentUnavailableView {
            Label { Text("Start a conversation", bundle: .module) } icon: { Image(systemName: "sparkles") }
        } description: {
            Text("Message the agent below to give it its first task.", bundle: .module)
        }
        .contentColumn(ContentWidth.statePanel)
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("agent-empty-state")
    }
}
