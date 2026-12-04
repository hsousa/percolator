import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Tasks tab's content for one agent, both apps (#926): the list (`TasksView`) while its provider has background
/// tasks, else why not (a tab restored from before the provider was known to lack them: closable like any tab).
public struct TasksSurface: View {
    let session: AgentSession
    let model: TasksModel
    let provider: ProviderInfo?

    public init(session: AgentSession, model: TasksModel, provider: ProviderInfo?) {
        self.session = session
        self.model = model
        self.provider = provider
    }

    public var body: some View {
        switch TasksGating.tabContent(provider: provider) {
        case .list:
            TasksView(session: session, model: model, providerName: ProviderDisplay.name(for: provider))
        case .unavailable(let name):
            ContentUnavailableView {
                Label { Text("No background tasks", bundle: .module) } icon: { Image(systemName: "list.bullet.rectangle") }
            } description: {
                Text("Background tasks aren't available for \(name).", bundle: .module)
            }
            .emptyStateFill()
            .accessibilityIdentifier("tasks-unavailable")
        }
    }
}
