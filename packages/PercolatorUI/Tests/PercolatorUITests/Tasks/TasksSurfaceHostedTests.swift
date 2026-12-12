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

    /// #1279: a subagent's detail draws in each state (`SubagentTranscriptPresentation`, Client/UI tests pin which): its
    /// prompt over "No transcript yet", the prompt then its turns, and no call at all. Hosting builds no accessibility
    /// tree; here: each draws and the call's page search ends.
    @Test func aSubagentsDetailDrawsInEachState() async {
        let call = ConversationItem.assistant(AssistantMessage(
            id: "m", parentToolUseID: nil, blocks: [.toolUse(ToolUse(id: "call", name: "Agent", input: .object([:])))]))
        let turn = ConversationItem.assistant(AssistantMessage(id: "s", parentToolUseID: "call", blocks: [.text("Found **3**")]))
        func task(toolUseID: String?, status: AgentTask.Status = .running) -> AgentTask {
            AgentTask(id: "a1", kind: .subagent, toolUseID: toolUseID, title: "Find callers", status: status,
                      startedAt: Date(timeIntervalSince1970: 0), prompt: "Find **every** caller")
        }
        for (items, task) in [([call], task(toolUseID: "call")), ([call], task(toolUseID: "call", status: .completed)),
                              ([call, turn], task(toolUseID: "call")), ([], task(toolUseID: nil))] {
            let source = IncrementalTranscriptTests.Source(items)
            let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
            session.start()
            #expect(await waitUntil { session.phase == .live })
            let window = TestWindow(width: 500, height: 400)
            let hosting = NSHostingView(rootView: TaskDetailView(task: task, session: session, model: TasksModel()))
            window.contentView = hosting
            window.show()
            hosting.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.05)
            #expect(hosting.fittingSize.height > 0)
            window.close()
            await session.stop()
        }
    }
}
#endif
