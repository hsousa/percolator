import Foundation
import Testing
@testable import PercolatorProtocol

/// The current build's keys against the last entry of `promptFirstFieldSurfaces`.
extension WireSurfaceTests {
    @Test func currentVersionMatchesItsPinnedPromptFirstFields() throws {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = HostID(rawValue: "h")
        let project = ProjectID(host: host, local: "p")
        let date = Date(timeIntervalSince1970: 0)
        let agent = Agent(id: AgentID(host: host, local: "a"), conversationID: nil, previousConversationIDs: [], accountID: "acc", unread: true)
        var session = Session(
            id: SessionID(host: host, local: "s"), projectID: project, name: "n", workspace: .root, status: .idle, agents: [agent],
            createdAt: date, lastActivityAt: date, namePending: true,
            git: GitSummary(branch: "main")
        )
        session.layout = session.effectiveLayout
        session.retitle = Retitle(turnsLeft: 3, renameBranch: true, prompt: "/ptr:issue 217")
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: host, local: "b"), url: "https://example.com", title: "t")]
        session.simulatorTabs = [SimulatorTab(id: SimulatorTabID(host: host, local: "sim"), udid: "U")]
        session.previewTabs = [PreviewTab(id: PreviewTabID(host: host, local: "pv"), path: "a.md")]
        session.panelTabs = [PanelTab(id: PanelTabID(host: host, local: "pn"), panel: "prs")]
        session.xcode = "27C5050"
        session.closedAgents = [agent]
        session.parentAgentID = agent.id
        let item = WorkItem(tracker: .github, key: "o/r#1", reference: "#1", repository: "o/r", url: "https://github.com/o/r/issues/1")
        session.workItem = item
        session.projectRequests = [ProjectRequest(id: "r", kind: .folder, path: "/p", reason: "r", requestedAt: date)]
        let current = try [
            "Session": keys(session),
            "WorkItem": keys(item),
            "SessionCreateParams": keys(SessionCreateParams(
                projectID: project, name: "n", workspace: .root, accountID: AccountID("acc"), prompt: "p", autoName: true, provider: .claude,
                settings: AgentSettings(model: "m"), agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), attachments: [], workItem: item
            )),
            "SessionPreviewParams": keys(SessionPreviewParams(projectID: project, name: "n", workspace: .root, prompt: "p")),
            "WorkspacePreview": keys(WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d", name: "n", autoNamed: true)),
            "SessionRenameParams": keys(SessionRenameParams(sessionID: session.id, name: "n", branch: "b")),
            "ProjectBranches": keys(ProjectBranches(branches: [], defaultBase: "HEAD")),
            "BranchInfo": keys(BranchInfo(name: "b", checkedOutIn: "/x")),
            "SetAccountParams": keys(SetAccountParams(sessionID: session.id, accountID: AccountID("acc"), restart: true, agentID: agent.id)),
        ]
        #expect(Self.promptFirstFieldSurfaces[ProtocolVersion.current] == current)
        let encoded = try PercolatorJSON.encoder().encode(WorkspaceRequest.existingBranch(name: "x"))
        #expect(Self.existingBranchEncodings[ProtocolVersion.current] == String(decoding: encoded, as: UTF8.self))
    }
}
