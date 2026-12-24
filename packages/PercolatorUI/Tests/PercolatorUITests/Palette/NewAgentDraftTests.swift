import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// New Agent (#1454): New Session's composer adding an agent to a session.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewAgentDraftTests {
    let source = FakeNewSessionSource()
    let project = PaletteFixtures.project("p1", name: "App")
    let session = PaletteFixtures.session("s", name: "S", project: "p1")

    init() {
        source.projects = [project, PaletteFixtures.project("p2", name: "Site")]
        source.providers = [NewSessionDraftTests.claude, NewSessionDraftTests.codex]
    }

    private func draft() -> NewSessionDraft {
        NewSessionDraft(host: .local, project: project.id, session: session.id, source: source)
    }

    @Test func aPromptAddsAnAgentWithThePicksToTheSession() async throws {
        let draft = draft()
        var listed: [AgentID] = []
        draft.onAgentListed = { agent, _ in listed.append(agent) }
        draft.setTarget(ProviderAccountChoice(provider: .codex, accountID: nil))
        draft.pick(AgentSettings(model: "gpt"))
        #expect(await draft.create(prompt: "Review the diff"))
        #expect(source.created.isEmpty, "no session")
        let sent = try #require(source.createdAgents.first)
        #expect(sent == AgentCreateParams(
            sessionID: session.id, agentID: sent.agentID, prompt: "Review the diff", provider: .codex, accountID: Account.systemID(for: .codex),
            settings: AgentSettings(model: "gpt")))
        #expect(listed == [sent.agentID].compactMap(\.self) && listed.count == 1)
        #expect(draft.isBlank && draft.picks == AgentSettings(), "the next one starts over")
    }

    @Test func aRefusalStaysOnThePageWithThePicks() async {
        let draft = draft()
        source.refusal = ProtocolError(code: .providerUnavailable, message: "no codex")
        draft.pick(AgentSettings(model: "opus"))
        #expect(await draft.create(prompt: "p") == false)
        #expect(draft.error != nil && draft.picks.model == "opus")
        #expect(await draft.create(prompt: "  ") == false)
        #expect(draft.error == "Type a prompt to start the agent." && source.createdAgents.count == 1)
    }

    /// The session decides both: no header, no such steps in ⌘K, no branches read.
    @Test func thereIsNoProjectOrWorkspaceToPick() async {
        let draft = draft()
        #expect(draft.page.id == "new-agent" && draft.page.title == "New Agent")
        #expect(draft.optionsItem.title == "New Agent")
        let options = draft.optionsItem.actions.map(\.id)
        #expect(options.first == "account" && !options.contains("project") && !options.contains("workspace"))
        draft.setProject(source.projects[1].id)
        #expect(draft.projectID == project.id)
        await draft.ensureBranches()
        #expect(source.branchReads == 0)
    }

    // MARK: Kept drafts

    @Test func aDismissedDraftIsKeptPerSession() {
        let drafts = NewAgentDrafts(), other = PaletteFixtures.session("other", name: "O", project: "p1")
        let first = drafts.draft(in: session, on: .local, source: source)
        first.seed("half a thought")
        #expect(drafts.draft(in: other, on: .local, source: source).isBlank)
        #expect(drafts.draft(in: session, on: .local, source: source) === first)
        #expect(drafts.draft(in: session, on: .local, source: FakeNewSessionSource()) !== first, "its store was replaced")
    }

    @Test func anAgentStartingLeavesABlankDraft() async {
        let drafts = NewAgentDrafts()
        let first = drafts.draft(in: session, on: .local, source: source)
        source.holdsCreate = true
        let create = Task { await first.create(prompt: "go") }
        #expect(await waitFor { source.createdAgents.count == 1 })
        #expect(drafts.draft(in: session, on: .local, source: source) !== first)
        source.release()
        #expect(await create.value)
    }

    @Test func draftsGoWithTheirSessionAndHost() {
        let drafts = NewAgentDrafts()
        let remote = PaletteFixtures.session("r", name: "R", project: "p", host: PaletteFixtures.studioID)
        let archived = PaletteFixtures.session("old", name: "A", project: "p1")
        for (session, host) in [(session, HostRef.local), (archived, .local), (remote, PaletteFixtures.studio)] {
            _ = drafts.draft(in: session, on: host, source: source)
        }
        var gone = archived
        gone.status = .archived
        drafts.prune(on: .local, keeping: [session, gone])
        #expect(Set(drafts.drafts.keys) == [session.id, remote.id], "another host's wait for theirs")
        drafts.prune(hosts: [.local])
        #expect(Set(drafts.drafts.keys) == [session.id])
    }
}
