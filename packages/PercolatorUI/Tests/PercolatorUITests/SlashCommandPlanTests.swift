import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlashCommandPlanTests {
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

    @Test func aCommandMidPromptIsJustTextOfAPrompt() {
        // The popover completes `/word`s anywhere (#269); only a message starting with one routes as a command.
        #expect(plan("run /clear please") == .send)
        #expect(plan("then /model opus") == .send)
        #expect(plan("try /terminal") == .send)
        #expect(plan("run /plugin now") == .send, "an unknown mid-prompt command gets no notice")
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

    @Test func sessionCommandsNeedTheirHooksElseTheyAreSentAsPrompts() {
        func plan(_ text: String, _ commands: SlashSessionCommands) -> SlashAction {
            SlashCommandPlan.action(
                for: text, known: Self.known, status: nil, canOpenTerminal: false, canClear: false, sessionCommands: commands)
        }
        #expect(plan("/archive", .all) == .archive)
        #expect(plan("/diff", .all) == .openDiff)
        #expect(plan("/fork", .all) == .fork)
        #expect(plan("/rename", .all) == .rename(nil))
        #expect(plan("/rename New title", .all) == .rename("New title"))
        #expect(plan("/archive", []) == .send)
        #expect(plan("/diff", [.archive, .fork, .rename]) == .send)
        #expect(plan("/fork", [.archive, .diff, .rename]) == .send)
        #expect(plan("/rename x", [.archive, .diff, .fork]) == .send)
    }

    @Test func forkIsDroppedFromTheHooksWhereForkIsNotOffered() {
        let hooks = SessionSlashHooks(archive: {}, rename: { _ in }, openDiff: {}, fork: {})
        #expect(hooks.commands == .all)
        #expect(hooks.offering(fork: true).commands == .all)
        #expect(hooks.offering(fork: false).commands == [.archive, .rename, .diff])
        #expect(SessionSlashHooks().commands.isEmpty)
    }

    @Test func sessionCommandsCountAsUsedUnlessTheyWereSentAsPrompts() {
        let action = SlashCommandPlan.action(
            for: "/archive", known: Self.known, status: nil, canOpenTerminal: false, canClear: false, sessionCommands: .all)
        #expect(SlashCommandPlan.usedCommand(for: "/archive", known: Self.known, action: action) == "archive")
        #expect(SlashCommandPlan.usedCommand(for: "/RENAME x", known: Self.known, action: .rename("x")) == "rename")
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

    // MARK: Other providers (#222)

    func other() -> StatusBarModel {
        let info = StatusBarModelTests.otherInfo
        return StatusBarModelTests.model(
            catalog: [ModelInfo(value: "gpt-5", displayName: "GPT 5")], provider: info)
    }

    @Test func aFullClaudeIDIsNotAppliedUnlistedForAnotherProvider() {
        guard case .reject = plan("/model claude-x", status: other()) else { Issue.record("expected a rejection"); return }
        #expect(plan("/model gpt-5", status: other()) == .apply(AgentSettings(model: "gpt-5")))
        #expect(plan("/model GPT 5", status: other()) == .apply(AgentSettings(model: "gpt-5")))
    }

    @Test func permissionsOffersTheProvidersModes() {
        guard case .choose(_, let choices) = plan("/permissions", status: other()) else { Issue.record("expected choices"); return }
        #expect(choices.map(\.id) == ["default", "yolo"])
        #expect(plan("/permissions yolo", status: other()) == .apply(AgentSettings(permissionMode: "yolo")))
        #expect(plan("/permissions Full access", status: other()) == .apply(AgentSettings(permissionMode: "yolo")))
        #expect(plan("/permissions default", status: other()) == .apply(AgentSettings(permissionMode: "default")))
        guard case .reject = plan("/permissions plan", status: other()) else { Issue.record("expected a rejection"); return }
    }

    @Test func claudeRejectsDontAsk() {
        guard case .reject = plan("/permissions dontAsk") else { Issue.record("expected a rejection"); return }
        let claude = StatusBarModelTests.model(provider: StatusBarModelTests.claudeInfo)
        guard case .reject = plan("/permissions dontAsk", status: claude) else { Issue.record("expected a rejection"); return }
        #expect(plan("/model claude-opus-4-1-20250805", status: claude) == .apply(AgentSettings(model: "claude-opus-4-1-20250805")))
    }

    @Test func terminalWithoutItsHookIsSentAsAPromptWhateverTheProvider() {
        #expect(plan("/terminal", status: other(), terminal: false) == .send)
        #expect(plan("/terminal", status: other(), terminal: false, clear: true) == .send)
        #expect(plan("/clear", status: other()) == .clear)
    }

    @Test func anEmptyKnownListPassesEveryWordThroughWithNoNotice() {
        let action = SlashCommandPlan.action(for: "/anything", known: [], status: other(), canOpenTerminal: false, canClear: true)
        #expect(action == .send)
        #expect(SlashCommandPlan.action(for: "/CLEAR", known: [], status: other(), canOpenTerminal: false, canClear: true) == .clear)
        #expect(SlashCommandPlan.action(for: "/Model GPT 5", known: [], status: other(), canOpenTerminal: false, canClear: true)
            == .apply(AgentSettings(model: "gpt-5")))
    }
}
