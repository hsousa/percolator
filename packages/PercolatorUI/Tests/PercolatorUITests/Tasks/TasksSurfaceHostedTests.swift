#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The Tasks tab's content both apps show (#926): the list for a provider with background tasks, else why not. Which one
/// is `TasksGating.tabContent` (Client tests); hosting builds no accessibility tree, so the ids are the apps' UI tests'
/// (`tasks-list`, `tasks-unavailable`). Here: each draws.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TasksSurfaceHostedTests {
    private func fittingHeight(provider: ProviderInfo?) -> Double {
        let source = IncrementalTranscriptTests.Source([])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        let window = TestWindow(width: 400, height: 300)
        let hosting = NSHostingView(rootView: TasksSurface(session: session, model: TasksModel(), provider: provider))
        window.contentView = hosting
        window.show()
        hosting.layoutSubtreeIfNeeded()
        let height = hosting.fittingSize.height
        window.close()
        return height
    }

    @Test func theListAndTheUnavailableNoticeBothDraw() {
        let without = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, backgroundTasks: false)
        #expect(TasksGating.tabContent(provider: without) == .unavailable(providerName: "Codex"))
        #expect(fittingHeight(provider: without) > 0)
        #expect(TasksGating.tabContent(provider: nil) == .list)
        #expect(fittingHeight(provider: nil) > 0)
    }
}
#endif
