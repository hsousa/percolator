import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SettingsModelTests {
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
        #expect(model.workspacePath == "/code/demo")
        #expect(model.branch == nil)
        #expect(model.title == "scratch")
        #expect(model.subtitle == "demo")
    }

    @Test func aWorktreeShowsItsPathAndBranch() {
        let session = Self.worktree("feature", branch: "feature/x")
        let model = SettingsModel(session: session, project: Self.project())
        #expect(!model.isHome)
        #expect(model.workspacePath == "/code/.worktrees/feature")
        #expect(model.branch == "feature/x")
        #expect(model.title == "feature")
        #expect(model.subtitle == "demo · feature/x")
    }

    @Test func aDetachedWorktreeHasNoBranch() {
        let session = Self.worktree("detached", branch: nil)
        let model = SettingsModel(session: session, project: Self.project())
        #expect(model.workspacePath == "/code/.worktrees/detached")
        #expect(model.branch == nil)
        #expect(model.subtitle == "demo")
    }

    // MARK: Project-only

    @Test func onlyTheHomeShowsTheProjectsSettings() {
        let home = Fixtures.session("demo", in: Self.project())
        #expect(SettingsModel(session: home, project: Self.project(home: home.id)).isHome)
        for session in [Self.worktree("feature", branch: "b"), Fixtures.session("scratch", in: Self.project())] {
            #expect(!SettingsModel(session: session, project: Self.project(home: home.id)).isHome)
        }
    }

    @Test func aSettingsTabStoredOnAnotherSessionStillDecodes() throws {
        let home = Fixtures.session("demo", in: Self.project())
        var other = Fixtures.session("scratch", in: Self.project())
        other.layout = SessionLayout(main: [.agent(other.agents[0].id), .settings])
        let decoded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(other))
        #expect(decoded.effectiveLayout.main.last == .settings)
        // The Settings tab shows the empty state there, never the project's settings.
        #expect(!SettingsModel(session: decoded, project: Self.project(home: home.id)).isHome)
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

    @Test func theIconRowShowsTheIconInEffect() {
        #expect(SettingsModel.iconDisplay(nil) == .none)
        #expect(SettingsModel.iconDisplay(ProjectSettings()) == .none)
        let symbol = ProjectSettings(entries: [.icon: ProjectSettingEntry(user: .icon(.symbol("hammer")), shared: .icon(.symbol("leaf")))])
        #expect(SettingsModel.iconDisplay(symbol) == .symbol("hammer"))
        let image = ProjectSettings(entries: [.icon: ProjectSettingEntry(shared: .icon(.image("assets/logo.png")))])
        #expect(SettingsModel.iconDisplay(image) == .image("logo.png"))
        let inherited = ProjectSettings(entries: [.icon: ProjectSettingEntry(inherited: .icon(.symbol("star")))])
        #expect(SettingsModel.iconDisplay(inherited) == .symbol("star"))
        // An unapplied Shared value isn't in effect.
        let gated = ProjectSettings(entries: [.icon: ProjectSettingEntry(shared: .icon(.symbol("leaf")), sharedApplied: false)])
        #expect(SettingsModel.iconDisplay(gated) == .none)
    }

    @Test func theLocalFileNoteShowsOnlyWhenTheFileIsTracked() {
        #expect(SettingsModel.localFileNote(nil) == nil)
        #expect(SettingsModel.localFileNote(ProjectSettings(sharedAvailable: true)) == nil)
        let note = SettingsModel.localFileNote(ProjectSettings(sharedAvailable: true, localFileTracked: true))
        #expect(note?.contains(".percolator.local.json") == true)
        #expect(note?.contains("git status") == true)
    }

    @Test func agentDefaultsTheProviderRefusesShowAsDefault() {
        let settings = ProjectSettings(entries: [
            .model: ProjectSettingEntry(user: .string("gpt-5")),
            .effort: ProjectSettingEntry(shared: .string("high")),
            .permissionMode: ProjectSettingEntry(user: .string("plan"), inherited: .string("auto")),
        ])
        let codex = ProviderInfo(
            id: .codex, displayName: "Codex", available: true,
            permissionModes: [ModeInfo(value: "full-access", label: "Full access")], effortLevels: ["ultra"])
        // Claude-only effort and mode in a Codex project: Default (nil), field by field.
        #expect(SettingsModel.agentDefaults(settings, provider: codex) == AgentSettings(model: "gpt-5"))
        // Unlisted provider (nil) = Claude's lists, as the daemon resolves it.
        #expect(SettingsModel.agentDefaults(settings, provider: nil) == AgentSettings(model: "gpt-5", effort: "high", permissionMode: "plan"))
        let codexValues = ProjectSettings(entries: [.effort: ProjectSettingEntry(user: .string("ultra"))])
        #expect(SettingsModel.agentDefaults(codexValues, provider: codex) == AgentSettings(effort: "ultra"))
        #expect(SettingsModel.agentDefaults(codexValues, provider: nil) == AgentSettings())
        #expect(SettingsModel.agentDefaults(nil, provider: nil) == AgentSettings())
    }

    @Test func theModelChoicesKeepAPickTheListDoesNotName() {
        let models = [ModelInfo(value: "opus", displayName: "Opus"), ModelInfo(value: "sonnet", displayName: "Sonnet")]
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
