import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// Host-wide agent defaults (#668): what Settings > Agents offers per provider, the CLI default it falls back to, and
/// where a project's Default comes from.
@Suite(.timeLimit(.minutes(1))) struct AgentDefaultsPresentationTests {
    static let catalog = [
        ModelInfo(value: "default", resolvedModel: "claude-opus-5-5", displayName: "Default (recommended)"),
        ModelInfo(value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus"),
        ModelInfo(value: "sonnet", displayName: "Sonnet"),
    ]
    static let codexCatalog = [ModelInfo(value: "gpt-6", displayName: "GPT-6"), ModelInfo(value: "gpt-6-luna", displayName: "GPT-6 Luna")]
    static let codex = ProviderInfo(
        id: .codex, displayName: "Codex", available: true,
        permissionModes: [
            ModeInfo(value: "read-only", label: "Read only"), ModeInfo(value: "auto", label: "Auto"),
            ModeInfo(value: "full-access", label: "Full access", dangerous: true),
        ],
        effortLevels: ["low", "ultra"])

    static func settings(
        agentDefaults: [ProviderID: AgentSettings]? = nil, cliDefaults: [ProviderID: AgentSettings]? = nil, legacy: AgentSettings? = nil
    ) -> HostSettings {
        HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, agentDefaults: agentDefaults, cliDefaults: cliDefaults,
            legacyAgentDefaults: legacy)
    }

    // MARK: CLI default

    @Test func claudesCLIDefaultIsWhatTheDaemonRead() {
        let host = Self.settings(cliDefaults: [.claude: AgentSettings(model: "sonnet", effort: "low")])
        #expect(AgentDefaultsPresentation.cliDefault(.claude, hostSettings: host, catalog: Self.catalog) == AgentSettings(model: "sonnet", effort: "low"))
        #expect(AgentDefaultsPresentation.cliDefault(.claude, hostSettings: Self.settings(), catalog: []) == AgentSettings())
        #expect(AgentDefaultsPresentation.cliDefault(.claude, hostSettings: nil, catalog: []) == AgentSettings())
    }

    /// Codex lists its default model first: what stands in until its probe answers.
    @Test func anotherProvidersCLIDefaultIsItsCatalogsFirstModel() {
        #expect(AgentDefaultsPresentation.cliDefault(.codex, hostSettings: nil, catalog: Self.codexCatalog) == AgentSettings(model: "gpt-6"))
        #expect(AgentDefaultsPresentation.cliDefault(.codex, hostSettings: nil, catalog: []) == AgentSettings())
    }

    // MARK: Pickers

    @Test func hostDefaultChoicesOfferEveryModeAndLeaveOutTheDefaultAlias() {
        let codex = AgentDefaultsPresentation.Choices(provider: Self.codex, catalog: Self.codexCatalog, current: AgentSettings())
        #expect(codex.modes == ["read-only", "auto", "full-access"])
        #expect(codex.efforts == ["low", "ultra"])
        #expect(codex.models.map(\.value) == ["gpt-6", "gpt-6-luna"])
        let claude = AgentDefaultsPresentation.Choices(provider: nil, catalog: Self.catalog, current: AgentSettings())
        #expect(claude.modes.contains("bypassPermissions"))
        #expect(claude.modes.contains("plan"))
        #expect(claude.models.map(\.value) == ["opus", "sonnet"])
    }

    /// A stored value the lists don't name still shows (a full model id, a value from a newer CLI).
    @Test func theCurrentValueIsAlwaysAChoice() {
        let current = AgentSettings(model: "claude-opus-4-1", effort: "max")
        let choices = AgentDefaultsPresentation.Choices(provider: Self.codex, catalog: Self.codexCatalog, current: current)
        #expect(choices.models.last?.value == "claude-opus-4-1")
        #expect(choices.efforts.last == "max")
    }

    /// The Default entry reads what the CLI applies: Claude reports the resolved model id, named by the catalog entry
    /// that resolves to it (never the `default` alias); "CLI default" only while unknown.
    @Test func theDefaultEntryNamesWhatTheCLIApplies() {
        let choices = AgentDefaultsPresentation.Choices(provider: nil, catalog: Self.catalog, current: AgentSettings())
        let cli = AgentSettings(model: "claude-opus-5-5", effort: "medium", permissionMode: "auto")
        #expect(choices.cliDefaultLabel(.model, cli: cli) == "Opus (CLI)")
        #expect(choices.cliDefaultLabel(.effort, cli: cli) == "Medium (CLI)")
        #expect(choices.cliDefaultLabel(.permissionMode, cli: cli) == "Auto (CLI)")
        #expect(choices.cliDefaultLabel(.model, cli: AgentSettings(model: "sonnet")) == "Sonnet (CLI)")
        #expect(choices.cliDefaultLabel(.model, cli: AgentSettings(model: "claude-x")) == "claude-x (CLI)")
        #expect(choices.cliDefaultLabel(.effort, cli: AgentSettings()) == "CLI default")
    }

    /// Before Claude's probe answers, its catalog's `default` entry still says which model the CLI picks.
    @Test func claudesCatalogDefaultStandsInForAnUnreadModel() {
        #expect(AgentDefaultsPresentation.cliDefault(.claude, hostSettings: nil, catalog: Self.catalog) == AgentSettings(model: "claude-opus-5-5"))
        let read = Self.settings(cliDefaults: [.claude: AgentSettings(effort: "medium")])
        #expect(AgentDefaultsPresentation.cliDefault(.claude, hostSettings: read, catalog: Self.catalog) == AgentSettings(model: "claude-opus-5-5", effort: "medium"))
    }

    // MARK: Not offered

    @Test func aModelTheCatalogDoesntListIsFlagged() {
        #expect(AgentDefaultsPresentation.notOfferedNote("gone-model", catalog: Self.catalog, providerName: "Claude")
            == "Not offered by Claude on this host")
        #expect(AgentDefaultsPresentation.notOfferedNote("opus", catalog: Self.catalog, providerName: "Claude") == nil)
        #expect(AgentDefaultsPresentation.notOfferedNote("claude-opus-5-5", catalog: Self.catalog, providerName: "Claude") == nil)
        // Unknown catalog: nothing to compare against.
        #expect(AgentDefaultsPresentation.notOfferedNote("gone-model", catalog: [], providerName: "Claude") == nil)
        #expect(AgentDefaultsPresentation.notOfferedNote(nil, catalog: Self.catalog, providerName: "Claude") == nil)
    }

    // MARK: Written but not applied

    /// The daemon publishes host defaults as written; one the provider refuses isn't used, and its picker says so.
    @Test func aWrittenValueTheProviderRefusesIsNotApplied() {
        let written = AgentSettings(model: "gpt-6", effort: "max", permissionMode: "plan")
        #expect(AgentDefaultsPresentation.applying(written, providerInfo: Self.codex) == AgentSettings(model: "gpt-6"))
        #expect(AgentDefaultsPresentation.notAppliedNote(.effort, written, providerInfo: Self.codex) == "Codex doesn't take this value, so new agents don't use it")
        #expect(AgentDefaultsPresentation.notAppliedNote(.permissionMode, written, providerInfo: Self.codex) != nil)
        #expect(AgentDefaultsPresentation.notAppliedNote(.model, written, providerInfo: Self.codex) == nil)
        // Claude not reported (or unavailable): its built-in lists, as the daemon checks.
        let unavailable = ProviderInfo(id: .claude, displayName: "Claude", available: false)
        #expect(AgentDefaultsPresentation.applying(AgentSettings(effort: "high", permissionMode: "bypassPermissions"), providerInfo: unavailable)
            == AgentSettings(effort: "high", permissionMode: "bypassPermissions"))
    }

    @Test func anUnattendedDefaultIsWarnedAbout() {
        #expect(AgentDefaultsPresentation.unattendedNote("full-access", providerInfo: Self.codex) != nil)
        #expect(AgentDefaultsPresentation.unattendedNote("bypassPermissions", providerInfo: nil) != nil)
        #expect(AgentDefaultsPresentation.unattendedNote("auto", providerInfo: Self.codex) == nil)
        #expect(AgentDefaultsPresentation.unattendedNote(nil, providerInfo: Self.codex) == nil)
    }

    /// The model Percolator passes (the project's pick, or an inherited global or host default) is the one checked
    /// against the catalog; the CLI's own default isn't Percolator's to warn about.
    @Test func theModelCheckedIsTheOnePercolatorPasses() {
        let cliOnly = Self.settings(cliDefaults: [.claude: AgentSettings(model: "opus[1m]")])
        #expect(AgentDefaultsPresentation.passedModel(pick: nil, provider: .claude, providerInfo: nil, hostSettings: cliOnly, catalog: Self.catalog) == nil)
        #expect(AgentDefaultsPresentation.passedModel(pick: "x", provider: .claude, providerInfo: nil, hostSettings: cliOnly, catalog: Self.catalog) == "x")
        let host = Self.settings(agentDefaults: [.claude: AgentSettings(model: "gone")])
        #expect(AgentDefaultsPresentation.passedModel(pick: nil, provider: .claude, providerInfo: nil, hostSettings: host, catalog: Self.catalog) == "gone")
    }

    // MARK: Legacy global agent.*

    @Test func theLegacyNoteNamesTheGlobalKeysThatWin() {
        #expect(AgentDefaultsPresentation.legacyNote(nil) == nil)
        #expect(AgentDefaultsPresentation.legacyNote(AgentSettings()) == nil)
        #expect(AgentDefaultsPresentation.legacyNote(AgentSettings(model: "haiku", permissionMode: "plan"))
            == "config.json also sets agent.model and agent.permissionMode for every provider; those win over the defaults here.")
    }

    // MARK: A project's Default

    /// Rank as the daemon resolves it: global `agent.*` (legacy) > host default > CLI default.
    @Test func aProjectsDefaultNamesWhereItComesFrom() {
        let host = Self.settings(
            agentDefaults: [.claude: AgentSettings(model: "opus", effort: "high")],
            cliDefaults: [.claude: AgentSettings(model: "sonnet", effort: "low")], legacy: AgentSettings(effort: "max"))
        let choices = AgentDefaultsPresentation.Choices(provider: nil, catalog: Self.catalog, current: AgentSettings())
        func label(_ field: HostSettingKey.AgentDefaultField) -> String {
            AgentDefaultsPresentation.projectDefaultLabel(field, provider: .claude, providerInfo: nil, hostSettings: host, catalog: Self.catalog, choices: choices)
        }
        #expect(label(.model) == "Default (Opus, host default)")
        #expect(label(.effort) == "Default (Max, global config)")
        #expect(label(.permissionMode) == "Default")
        let cliOnly = Self.settings(cliDefaults: [.claude: AgentSettings(model: "sonnet")])
        #expect(AgentDefaultsPresentation.projectDefaultLabel(.model, provider: .claude, providerInfo: nil, hostSettings: cliOnly, catalog: Self.catalog, choices: choices)
            == "Default (Sonnet, CLI)")
    }

    /// A legacy value the project's provider refuses is skipped, as the daemon drops it; a Claude host default never
    /// shows under a Codex project.
    @Test func aProjectsDefaultFollowsItsProvider() {
        let host = Self.settings(
            agentDefaults: [.claude: AgentSettings(model: "opus"), .codex: AgentSettings(effort: "ultra")], legacy: AgentSettings(permissionMode: "plan"))
        let choices = AgentDefaultsPresentation.Choices(provider: Self.codex, catalog: Self.codexCatalog, current: AgentSettings())
        func label(_ field: HostSettingKey.AgentDefaultField) -> String {
            AgentDefaultsPresentation.projectDefaultLabel(
                field, provider: .codex, providerInfo: Self.codex, hostSettings: host, catalog: Self.codexCatalog, choices: choices)
        }
        #expect(label(.model) == "Default (GPT-6, CLI)")
        #expect(label(.effort) == "Default (ultra, host default)")
        #expect(label(.permissionMode) == "Default")
    }
}
