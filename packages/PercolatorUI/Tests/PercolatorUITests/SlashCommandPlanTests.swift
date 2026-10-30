import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct SlashCommandPlanTests {
    static let known = ["compact"]

    func status(_ agent: Agent = StatusBarModelTests.agent()) -> StatusBarModel { StatusBarModelTests.model(agent) }

    func plan(
        _ text: String, status: StatusBarModel? = StatusBarModelTests.model(), terminal: Bool = true, clear: Bool = true
    ) -> SlashAction {
        SlashCommandPlan.action(for: text, known: Self.known, status: status, canOpenTerminal: terminal, canClear: clear)
    }

    // MARK: Routing into actions

    @Test func plainTextAndKnownCommandsAreSentAsPrompts() {
        #expect(plan("hello") == .send)
        #expect(plan("/compact") == .send)
        #expect(plan("/usr/bin/env") == .send)
    }

    @Test func onlyNoticesThatAnswerACommandHideThePopover() {
        #expect(!ComposerNotice.hidesSlashPopover(nil))
        #expect(!ComposerNotice.hidesSlashPopover(.unknownCommand("x")))
        #expect(ComposerNotice.hidesSlashPopover(.invalid("no")))
        #expect(ComposerNotice.hidesSlashPopover(.failure("no")))
        #expect(ComposerNotice.hidesSlashPopover(.choices(command: "model", [])))
    }

    @Test func anUnknownCommandIsSentAfterANotice() {
        #expect(plan("/plugin") == .sendWithNotice("plugin"))
    }

    @Test func noNoticeWhileClaudeHasListedNoCommands() {
        let action = SlashCommandPlan.action(for: "/plugin", known: [], status: nil, canOpenTerminal: true, canClear: true)
        #expect(action == .send)
    }

    @Test func theHostsCommandsStandInWhileTheAgentAndProjectHaveNone() {
        let known = SlashCommandSource.known(live: [], project: nil, host: ["compact"])
        let action = SlashCommandPlan.action(for: "/plugin", known: known, status: nil, canOpenTerminal: true, canClear: true)
        #expect(action == .sendWithNotice("plugin"))
        #expect(SlashCommandPlan.action(for: "/compact", known: known, status: nil, canOpenTerminal: true, canClear: true) == .send)
    }

    @Test func aProjectCommandTheAgentsListOmitsGetsNoNotice() {
        let known = SlashCommandSource.known(live: ["compact"], project: ["deploy"], host: [])
        #expect(SlashCommandPlan.action(for: "/deploy", known: known, status: nil, canOpenTerminal: true, canClear: true) == .send)
        #expect(SlashCommandPlan.action(for: "/compact", known: known, status: nil, canOpenTerminal: true, canClear: true) == .send)
    }

    @Test func terminalAndClearNeedTheirHooksElseTheyAreSentAsPrompts() {
        #expect(plan("/terminal") == .openTerminal)
        #expect(plan("/clear") == .clear)
        #expect(plan("/terminal", terminal: false) == .send)
        #expect(plan("/clear", clear: false) == .send)
    }

    @Test func settingsCommandsNeedAStatusBarElseTheyAreSentAsPrompts() {
        #expect(plan("/model opus", status: nil) == .send)
        #expect(plan("/effort high", status: nil) == .send)
        #expect(plan("/permissions plan", status: nil) == .send)
    }

    // MARK: /model

    @Test func modelMatchesTheCatalogByValueOrNameIgnoringCaseAndSpacing() {
        #expect(plan("/model opus") == .apply(AgentSettings(model: "opus")))
        #expect(plan("/model OPUS") == .apply(AgentSettings(model: "opus")))
        #expect(plan("/model default") == .apply(AgentSettings(model: "default")))
        #expect(plan("/model Sonnet 4.5") == .apply(AgentSettings(model: "claude-sonnet-4-5")))
        #expect(plan("/model claude-sonnet-4-5") == .apply(AgentSettings(model: "claude-sonnet-4-5")))
    }

    @Test func aModelPickKeepsTheAgentsOtherPicks() {
        let agent = StatusBarModelTests.agent(settings: AgentSettings(model: "haiku", effort: "low", permissionMode: "plan"))
        #expect(plan("/model opus", status: status(agent)) == .apply(AgentSettings(model: "opus", effort: "low", permissionMode: "plan")))
    }

    @Test func anUnknownModelIsRejectedWithTheValidOnes() {
        guard case .reject(let message) = plan("/model gpt-9") else { Issue.record("expected a rejection"); return }
        #expect(message.contains("gpt-9"))
        #expect(message.contains("Opus") && message.contains("Haiku"))
        guard case .reject = plan("/model nope") else { Issue.record("expected a rejection"); return }
        guard case .reject = plan("/model claude-") else { Issue.record("expected a rejection"); return }
        guard case .reject = plan("/model Claude-opus-9") else { Issue.record("expected a rejection"); return }
    }

    @Test func aFullModelIDTheCatalogDoesNotListIsAppliedAsTyped() {
        #expect(plan("/model claude-opus-4-1-20250805") == .apply(AgentSettings(model: "claude-opus-4-1-20250805")))
        #expect(plan("/model claude-sonnet-4-5[1m]") == .apply(AgentSettings(model: "claude-sonnet-4-5[1m]")))
        // A catalog entry still wins (and aliases are unchanged).
        #expect(plan("/model claude-sonnet-4-5") == .apply(AgentSettings(model: "claude-sonnet-4-5")))
        #expect(plan("/model opus") == .apply(AgentSettings(model: "opus")))
        #expect(!SlashSettingsResolver.isFullModelID("claude-opus 4"))
    }

    @Test func aBareModelOffersEveryCatalogEntryInMenuOrder() {
        guard case .choose(let command, let choices) = plan("/model") else { Issue.record("expected choices"); return }
        #expect(command == "model")
        #expect(choices.map(\.id) == ["default", "opus", "haiku", "claude-sonnet-4-5"])
        #expect(choices[1].label == "Opus")
        #expect(choices[1].settings == AgentSettings(model: "opus"))
    }

    // MARK: /effort

    @Test func effortUsesTheLevelsOfTheCheckedModel() {
        let haiku = status(StatusBarModelTests.agent(settings: AgentSettings(model: "haiku")))
        #expect(plan("/effort low", status: haiku) == .apply(AgentSettings(model: "haiku", effort: "low")))
        #expect(plan("/effort Medium", status: haiku) == .apply(AgentSettings(model: "haiku", effort: "medium")))
        guard case .reject(let message) = plan("/effort high", status: haiku) else { Issue.record("expected a rejection"); return }
        #expect(message.contains("high"))
    }

    @Test func effortAcceptsTheLabelAndAllLevelsWithoutAModelPick() {
        #expect(plan("/effort extra high") == .apply(AgentSettings(effort: "xhigh")))
        #expect(plan("/effort max") == .apply(AgentSettings(effort: "max")))
        guard case .choose(_, let choices) = plan("/effort") else { Issue.record("expected choices"); return }
        #expect(choices.map(\.id) == ["low", "medium", "high", "xhigh", "max"])
    }

    // MARK: /permissions

    @Test func permissionsAcceptsModesLabelsAndTheDefaultAlias() {
        #expect(plan("/permissions plan") == .apply(AgentSettings(permissionMode: "plan")))
        #expect(plan("/permissions acceptEdits") == .apply(AgentSettings(permissionMode: "acceptEdits")))
        #expect(plan("/permissions Accept edits") == .apply(AgentSettings(permissionMode: "acceptEdits")))
        #expect(plan("/permissions default") == .apply(AgentSettings(permissionMode: "manual")))
        #expect(plan("/permissions bypass permissions") == .apply(AgentSettings(permissionMode: "bypassPermissions")))
        guard case .reject = plan("/permissions yolo") else { Issue.record("expected a rejection"); return }
        guard case .choose(_, let choices) = plan("/permissions") else { Issue.record("expected choices"); return }
        #expect(choices.map(\.id) == StatusBarModel.modes)
    }
}
