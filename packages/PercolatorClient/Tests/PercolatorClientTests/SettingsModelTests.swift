import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct SettingsModelTests {
    static func project(home: SessionID? = nil) -> Project {
        var project = Fixtures.project("demo")
        project.path = "/code/demo"
        project.homeSessionID = home
        return project
    }

    static func worktree(_ name: String, branch: String?, status: SessionStatus = .idle) -> Session {
        Fixtures.session(
            name, in: project(), status: status,
            workspace: .worktree(path: "/code/.worktrees/\(name)", branch: branch, baseRef: "main", owned: true)
        )
    }

    // MARK: Workspace

    @Test func theRootHomeIsTheProjectFolderNamedAfterTheProject() {
        let home = Fixtures.session("demo", in: Self.project())
        let model = SettingsModel(session: home, project: Self.project(home: home.id))
        #expect(model.isHome)
        #expect(model.workspaceKind == "Project folder")
        #expect(model.workspacePath == "/code/demo")
        #expect(model.branch == nil)
        #expect(model.title == "demo")
        #expect(model.subtitle == "Home")
    }

    @Test func aRootSessionThatIsNotTheHomeKeepsItsNameAndTheProjectSubtitle() {
        let home = Fixtures.session("demo", in: Self.project())
        let other = Fixtures.session("scratch", in: Self.project())
        let model = SettingsModel(session: other, project: Self.project(home: home.id))
        #expect(!model.isHome)
        #expect(model.workspaceKind == "Project folder")
        #expect(model.workspacePath == "/code/demo")
        #expect(model.branch == nil)
        #expect(model.title == "scratch")
        #expect(model.subtitle == "demo")
    }

    @Test func aWorktreeShowsItsPathAndBranch() {
        let session = Self.worktree("feature", branch: "feature/x")
        let model = SettingsModel(session: session, project: Self.project())
        #expect(!model.isHome)
        #expect(model.workspaceKind == "Worktree")
        #expect(model.workspacePath == "/code/.worktrees/feature")
        #expect(model.branch == "feature/x")
        #expect(model.title == "feature")
        #expect(model.subtitle == "demo · feature/x")
    }

    @Test func aDetachedWorktreeHasNoBranch() {
        let session = Self.worktree("detached", branch: nil)
        let model = SettingsModel(session: session, project: Self.project())
        #expect(model.workspaceKind == "Worktree")
        #expect(model.workspacePath == "/code/.worktrees/detached")
        #expect(model.branch == nil)
        #expect(model.subtitle == "demo")
    }

    // MARK: Account and archive

    @Test func theAccountLocksOnceAnAgentHasAConversation() {
        var session = Fixtures.session("s", in: Self.project())
        #expect(!SettingsModel(session: session, project: Self.project()).accountLocked)
        session.agents[0].claudeSessionID = "c-1"
        #expect(SettingsModel(session: session, project: Self.project()).accountLocked)
    }

    @Test func onlyALiveSessionThatIsNotTheHomeCanBeArchived() {
        let home = Fixtures.session("demo", in: Self.project())
        #expect(!SettingsModel(session: home, project: Self.project(home: home.id)).canArchive)
        let live = Self.worktree("live", branch: "b")
        #expect(SettingsModel(session: live, project: Self.project(home: home.id)).canArchive)
        let archived = Self.worktree("old", branch: "b", status: .archived)
        #expect(!SettingsModel(session: archived, project: Self.project(home: home.id)).canArchive)
    }

    // MARK: Pages

    @Test func theHomeHasASessionAndAProjectPageAndOpensOnProject() {
        let home = Fixtures.session("demo", in: Self.project())
        let model = SettingsModel(session: home, project: Self.project(home: home.id))
        #expect(model.pages == [.session, .project])
        #expect(model.defaultPage == .project)
        #expect(model.page(for: nil) == .project)
        #expect(model.page(for: .session) == .session)
        #expect(model.page(for: .project) == .project)
    }

    @Test func anyOtherSessionHasOnlyTheSessionPage() {
        let home = Fixtures.session("demo", in: Self.project())
        for session in [Self.worktree("feature", branch: "b"), Fixtures.session("scratch", in: Self.project())] {
            let model = SettingsModel(session: session, project: Self.project(home: home.id))
            #expect(model.pages == [.session])
            #expect(model.defaultPage == .session)
            // A project pick never shows the project's settings outside the home.
            #expect(model.page(for: .project) == .session)
            #expect(model.page(for: nil) == .session)
        }
    }

    // MARK: Helpers

    @Test func anEditedProjectNameIsSentTrimmed() {
        #expect(SettingsModel.projectNameCommit("  renamed  ", baseline: "demo") == .send("renamed"))
    }

    @Test func anUntouchedProjectNameFieldSendsNothingSoARemoteRenameSurvives() {
        // The field still holds the name it was seeded with while the project was renamed elsewhere.
        #expect(SettingsModel.projectNameCommit("demo", baseline: "demo") == .revert)
        #expect(SettingsModel.projectNameCommit("demo ", baseline: "demo") == .revert)
    }

    @Test func anEmptyOrBlankProjectNameRevertsWithoutSending() {
        #expect(SettingsModel.projectNameCommit("", baseline: "demo") == .revert)
        #expect(SettingsModel.projectNameCommit("   \n", baseline: "demo") == .revert)
    }

    @Test func aProjectNameEqualToTheCommittedBaselineIsNotSentAgain() {
        #expect(SettingsModel.projectNameCommit("renamed", baseline: "renamed") == .revert)
    }

    @Test func anAgentDefaultPickKeepsTheOtherFields() {
        let current = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        #expect(
            SettingsModel.agentDefaults(current, setting: .effort, to: "low")
                == AgentSettings(model: "opus", effort: "low", permissionMode: "plan")
        )
        #expect(
            SettingsModel.agentDefaults(current, setting: .model, to: nil)
                == AgentSettings(model: nil, effort: "high", permissionMode: "plan")
        )
        #expect(
            SettingsModel.agentDefaults(nil, setting: .permissionMode, to: "auto") == AgentSettings(permissionMode: "auto")
        )
        // Clearing the last field sends all-nil, which clears the defaults.
        #expect(SettingsModel.agentDefaults(AgentSettings(effort: "max"), setting: .effort, to: nil).isEmpty)
    }

    @Test func theModelChoicesKeepAPickTheListDoesNotName() {
        let models = [ClaudeModel(value: "opus", displayName: "Opus"), ClaudeModel(value: "sonnet", displayName: "Sonnet")]
        #expect(SettingsModel.modelChoices(models, current: nil).map(\.value) == ["opus", "sonnet"])
        #expect(SettingsModel.modelChoices(models, current: "opus").map(\.value) == ["opus", "sonnet"])
        let kept = SettingsModel.modelChoices(models, current: "claude-opus-4-7")
        #expect(kept.map(\.value) == ["opus", "sonnet", "claude-opus-4-7"])
        #expect(kept.last?.displayName == "claude-opus-4-7")
    }

    @Test func aPickerKeepsAStoredValueItsListDoesNotName() {
        #expect(SettingsModel.choices(["low", "high"], current: nil) == ["low", "high"])
        #expect(SettingsModel.choices(["low", "high"], current: "high") == ["low", "high"])
        #expect(SettingsModel.choices(["manual", "plan"], current: "default") == ["manual", "plan", "default"])
    }

    @Test func theTrustStatusReadsAsNoCommandsTrustedOrNeedsReview() {
        #expect(SettingsModel.trustLabel(nil) == "No commands")
        #expect(SettingsModel.trustLabel(.noCommands) == "No commands")
        #expect(SettingsModel.trustLabel(.trusted) == "Trusted")
        #expect(SettingsModel.trustLabel(.untrusted) == "Needs review")
        #expect(SettingsModel.trustLabel(.changed) == "Needs review")
    }

    @Test func theCommandsFootnoteExplainsEachStateAndMatchesTheLabel() {
        let states: [TrustState?] = [nil, .noCommands, .trusted, .untrusted, .changed]
        let notes = states.map(SettingsModel.trustFootnote)
        #expect(notes.allSatisfy { !$0.isEmpty })
        #expect(notes[0] == notes[1], "unknown reads as no commands, like the label")
        #expect(Set(notes).count == 4)
        #expect(SettingsModel.trustFootnote(.noCommands).contains("none"))
        #expect(SettingsModel.trustFootnote(.untrusted).contains("don't run"))
    }
}
