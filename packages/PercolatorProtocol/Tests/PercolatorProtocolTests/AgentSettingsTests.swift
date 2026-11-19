import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AgentSettingsTests {
    static let host = HostID(rawValue: "studio")
    static let date = Date(timeIntervalSince1970: 1_792_000_000)
    static let agentID = AgentID(host: host, local: "a1")
    static let projectID = ProjectID(host: host, local: "p1")

    static func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    // MARK: over

    @Test func overIsFieldWise() {
        let own = AgentSettings(model: "opus", effort: nil, permissionMode: "plan")
        let fallback = AgentSettings(model: "sonnet", effort: "high", permissionMode: "auto")
        #expect(own.over(fallback) == AgentSettings(model: "opus", effort: "high", permissionMode: "plan"))
    }

    @Test func overWithNilFallbackKeepsSelf() {
        let own = AgentSettings(model: "opus")
        #expect(own.over(nil) == own)
        #expect(AgentSettings().over(nil).isEmpty)
    }

    @Test func overAnEmptySelfTakesTheFallback() {
        let fallback = AgentSettings(model: "sonnet", effort: "low", permissionMode: "dontAsk")
        #expect(AgentSettings().over(fallback) == fallback)
    }

    @Test func isEmptyOnlyWhenEveryFieldIsNil() {
        #expect(AgentSettings().isEmpty)
        #expect(!AgentSettings(effort: "low").isEmpty)
    }

    // MARK: validation

    @Test func allNilIsValid() {
        #expect(AgentSettings().validationError() == nil)
    }

    @Test func aTypicalSettingIsValid() {
        #expect(AgentSettings(model: "claude-opus-4-1", effort: "xhigh", permissionMode: "acceptEdits").validationError() == nil)
    }

    @Test func emptyModelIsRefused() {
        #expect(AgentSettings(model: "").validationError() != nil)
    }

    @Test func modelLengthIsBounded() {
        #expect(AgentSettings(model: String(repeating: "a", count: 128)).validationError() == nil)
        #expect(AgentSettings(model: String(repeating: "a", count: 129)).validationError() != nil)
    }

    @Test func modelLengthIsCountedInBytes() {
        // 128 characters (each an "e" with a combining acute accent), 384 bytes.
        let combining = String(repeating: "e\u{301}", count: 128)
        #expect(combining.count == 128)
        #expect(AgentSettings(model: combining).validationError() != nil)
        let ascii = String(repeating: "a", count: 128)
        #expect(ascii.utf8.count == 128)
        #expect(AgentSettings(model: ascii).validationError() == nil)
    }

    @Test func whitespaceOnlyModelIsEmpty() {
        #expect(AgentSettings(model: "  ").validationError() == "model is empty")
        #expect(AgentSettings(model: " \t").validationError() == "model is empty")
    }

    @Test func modelWithControlCharactersIsRefused() {
        #expect(AgentSettings(model: "opus\nsonnet").validationError() != nil)
        #expect(AgentSettings(model: "opus\u{0}").validationError() != nil)
        #expect(AgentSettings(model: "opus\u{2028}x").validationError() != nil)
    }

    @Test func unknownEffortIsRefusedAndEveryLevelAccepted() {
        #expect(AgentSettings(effort: "extreme").validationError() != nil)
        for level in AgentSettings.effortLevels { #expect(AgentSettings(effort: level).validationError() == nil) }
    }

    @Test func unknownModeIsRefusedAndEveryModeAndDefaultAccepted() {
        #expect(AgentSettings(permissionMode: "yolo").validationError() != nil)
        for mode in AgentSettings.permissionModes { #expect(AgentSettings(permissionMode: mode).validationError() == nil) }
        #expect(AgentSettings(permissionMode: "default").validationError() == nil)
    }

    @Test func keepingValidDropsEachRefusedFieldOnItsOwn() {
        let codex = ProviderInfo(
            id: .codex, displayName: "Codex", available: true,
            permissionModes: [ModeInfo(value: "full-access", label: "Full access", dangerous: true)], effortLevels: ["ultra"])
        let claudeOnly = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        #expect(claudeOnly.keepingValid(for: codex) == AgentSettings(model: "opus"))
        #expect(claudeOnly.keepingValid() == claudeOnly)
        let codexOnly = AgentSettings(effort: "ultra", permissionMode: "full-access")
        #expect(codexOnly.keepingValid(for: codex) == codexOnly)
        #expect(codexOnly.keepingValid() == AgentSettings())
        let long = String(repeating: "m", count: AgentSettings.maxModelLength + 1)
        #expect(AgentSettings(model: long, effort: "low").keepingValid() == AgentSettings(effort: "low"))
        #expect(AgentSettings(model: "opus\u{7}", permissionMode: "plan").keepingValid() == AgentSettings(permissionMode: "plan"))
        #expect(AgentSettings(model: "  ").keepingValid() == AgentSettings())
    }

    /// A mode that runs unattended (#668): the provider's `dangerous` ones; Claude's `bypassPermissions` also without its info.
    @Test func dangerousModesAreTheProvidersFlaggedOnesAndClaudesBypass() {
        let codex = ProviderInfo(
            id: .codex, displayName: "Codex", available: true,
            permissionModes: [ModeInfo(value: "full-access", label: "Full access", dangerous: true), ModeInfo(value: "read-only", label: "Read only")])
        #expect(AgentSettings.isDangerous(mode: "full-access", for: codex))
        #expect(!AgentSettings.isDangerous(mode: "read-only", for: codex))
        #expect(!AgentSettings.isDangerous(mode: "bypassPermissions", for: codex))
        #expect(AgentSettings.isDangerous(mode: "bypassPermissions", for: nil))
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: false)
        #expect(AgentSettings.isDangerous(mode: "bypassPermissions", for: claude))
        #expect(!AgentSettings.isDangerous(mode: "plan", for: claude))
        #expect(!AgentSettings.isDangerous(mode: "full-access", for: nil))
    }

    // MARK: round trips

    @Test func newTypesRoundTrip() throws {
        let settings = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        #expect(try Self.roundTrip(settings) == settings)
        let context = ContextUsage(usedTokens: 1200, windowTokens: 200_000)
        #expect(try Self.roundTrip(context) == context)
        #expect(try Self.roundTrip(ContextUsage(usedTokens: 5)) == ContextUsage(usedTokens: 5))
        let window = UsageWindow(utilization: 42.5, resetsAt: Self.date)
        #expect(try Self.roundTrip(window) == window)
        let usage = AccountUsage(fiveHour: window, sevenDay: UsageWindow(utilization: 3), updatedAt: Self.date)
        #expect(try Self.roundTrip(usage) == usage)
        let model = ModelInfo(value: "opus", resolvedModel: "claude-opus", displayName: "Opus", description: "d", effortLevels: ["low", "high"])
        #expect(try Self.roundTrip(model) == model)
        let params = SetAgentSettingsParams(agentID: Self.agentID, settings: settings)
        #expect(try Self.roundTrip(params) == params)
    }

    @Test func accountUsageRoundTripsWithAPlan() throws {
        let usage = AccountUsage(fiveHour: UsageWindow(utilization: 0.5), updatedAt: Self.date, plan: "Claude Pro")
        #expect(try Self.roundTrip(usage) == usage)
        let planOnly = AccountUsage(updatedAt: Self.date, plan: "Claude Max")
        #expect(try Self.roundTrip(planOnly) == planOnly)
    }

    @Test func aSanitizedPlanLosesControlAndBidiCharactersThenIsTrimmedAndCapped() {
        #expect(AccountUsage.sanitizedPlan(" \u{202E}Claude\u{0007} Pro\u{200F}\n") == "Claude Pro")
        #expect(AccountUsage.sanitizedPlan("\u{2066}\u{0001} ") == nil)
        let exact = String(repeating: "p", count: AccountUsage.maxPlanLength)
        #expect(AccountUsage.sanitizedPlan("\u{202A}" + exact + "\u{202C}") == exact)
        #expect(AccountUsage.sanitizedPlan(exact + "p") == nil)
    }

    @Test func accountUsageWithoutAPlanDecodesWithANilPlan() throws {
        let old = AccountUsage(fiveHour: UsageWindow(utilization: 0.5), updatedAt: Self.date)
        let data = try PercolatorJSON.encoder().encode(old)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(json?["plan"] == nil, "an older peer's entry has no plan key")
        let decoded = try PercolatorJSON.decoder().decode(AccountUsage.self, from: data)
        #expect(decoded.plan == nil)
        #expect(decoded == old)
    }

    @Test func aMalformedModelWeeklyDecodesAsUnknownWithoutFailingTheEntry() throws {
        let json = Data(#"{"updatedAt":"1970-01-01T00:00:00Z","plan":"Claude Pro","modelWeekly":[{"name":5,"window":{"utilization":0.1}}]}"#.utf8)
        let usage = try PercolatorJSON.decoder().decode(AccountUsage.self, from: json)
        #expect(usage.modelWeekly == nil)
        #expect(usage.plan == "Claude Pro")
    }

    @Test func accountUsageModelWeeklyRoundTripsAndOldEntriesDecodeNil() throws {
        let window = UsageWindow(utilization: 0.4, resetsAt: Self.date, durationMinutes: 10080)
        let usage = AccountUsage(updatedAt: Self.date, modelWeekly: [ModelUsageWindow(name: "Sonnet", window: window)])
        #expect(try Self.roundTrip(usage) == usage)
        let empty = AccountUsage(updatedAt: Self.date, modelWeekly: [])
        #expect(try Self.roundTrip(empty).modelWeekly == [])
        let nilList = AccountUsage(updatedAt: Self.date)
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(nilList)) as? [String: Any]
        #expect(json?["modelWeekly"] == nil)
        let old = Data(#"{"updatedAt":"1970-01-01T00:00:00Z"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(AccountUsage.self, from: old).modelWeekly == nil)
    }

    @Test func sanitizedModelNameStripsAndBounds() {
        #expect(AccountUsage.sanitizedModelName(" \u{202E}Son\u{0007}net\u{200F}\n") == "Sonnet")
        #expect(AccountUsage.sanitizedModelName("\u{2066}\u{0001} ") == nil)
        let exact = String(repeating: "m", count: AccountUsage.maxModelNameLength)
        #expect(AccountUsage.sanitizedModelName(exact) == exact)
        #expect(AccountUsage.sanitizedModelName(exact + "m") == nil)
    }

    @Test func agentWithTheNewFieldsRoundTrips() throws {
        let agent = Agent(
            id: Self.agentID, conversationID: "c", previousConversationIDs: [],
            settings: AgentSettings(model: "opus"), effective: AgentSettings(model: "opus", effort: "high"),
            context: ContextUsage(usedTokens: 10, windowTokens: 100))
        #expect(try Self.roundTrip(agent) == agent)
    }

    @Test func agentWithoutTheNewFieldsDecodesWithNils() throws {
        let agent = try Self.decode(Agent.self, #"{"id":"studio:a1","previousConversationIDs":[]}"#)
        #expect(agent.settings == nil)
        #expect(agent.effective == nil)
        #expect(agent.context == nil)
    }

    @Test func agentWithWrongTypedNewFieldsDecodesThemAsNil() throws {
        let json = #"{"id":"studio:a1","previousConversationIDs":[],"settings":5,"effective":[1],"context":"x","conversationID":"c"}"#
        let agent = try Self.decode(Agent.self, json)
        #expect(agent.settings == nil)
        #expect(agent.effective == nil)
        #expect(agent.context == nil)
        #expect(agent.conversationID == "c")
    }

    @Test func agentWithAnUnknownExtraFieldStillDecodes() throws {
        let json = #"{"id":"studio:a1","previousConversationIDs":[],"settings":{"model":"opus","future":1},"somethingNew":{"x":1}}"#
        let agent = try Self.decode(Agent.self, json)
        #expect(agent.settings == AgentSettings(model: "opus"))
    }

    @Test func projectWithoutAgentDefaultsDecodes() throws {
        let project = try Self.decode(Project.self, #"{"id":"studio:p1","name":"n","path":"/","isGitRepository":true}"#)
        #expect(project.agentDefaults == nil)
    }

    @Test func snapshotWithoutUsageOrCatalogDecodesToEmpty() throws {
        let snapshot = try Self.decode(Snapshot.self, #"{"projects":[],"sessions":[]}"#)
        #expect(snapshot.usage.isEmpty)
        #expect(snapshot.modelCatalogs.isEmpty)
    }

    @Test func snapshotWithUsageAndCatalogRoundTrips() throws {
        let snapshot = Snapshot(
            projects: [], sessions: [],
            usage: ["default": AccountUsage(fiveHour: UsageWindow(utilization: 10), updatedAt: Self.date)],
            modelCatalogs: [.claude: [ModelInfo(value: "opus", displayName: "Opus")]])
        #expect(try Self.roundTrip(snapshot) == snapshot)
    }

    @Test func usageEncodesAsAJSONObjectKeyedByAccountID() throws {
        let usage: [AccountID: AccountUsage] = ["default": AccountUsage(sevenDay: UsageWindow(utilization: 1), updatedAt: Self.date)]
        let data = try PercolatorJSON.encoder().encode(Snapshot(projects: [], sessions: [], usage: usage))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let encoded = try #require(object["usage"] as? [String: Any])
        #expect(Array(encoded.keys) == ["default"])
        let entry = try #require(encoded["default"] as? [String: Any])
        #expect(entry["sevenDay"] != nil)
        #expect(entry["fiveHour"] == nil)
    }

    // MARK: envelopes

    @Test func requestsAndEventsRoundTripThroughEnvelope() throws {
        let settings = AgentSettings(model: "opus", effort: "max", permissionMode: "plan")
        let usage: [AccountID: AccountUsage] = ["default": AccountUsage(fiveHour: UsageWindow(utilization: 7, resetsAt: Self.date), updatedAt: Self.date)]
        let envelopes: [Envelope] = [
            .request(id: 1, .agentSetSettings(SetAgentSettingsParams(agentID: Self.agentID, settings: settings))),
            .request(id: 2, .projectUpdateSetting(UpdateProjectSettingParams(projectID: Self.projectID, key: .effort, user: .set(.string("max"))))),
            .event(SequencedEvent(seq: 3, event: .usageUpdated(usage))),
            .event(SequencedEvent(seq: 4, event: .modelCatalogUpdated(provider: .claude, models: [ModelInfo(value: "opus", displayName: "Opus")]))),
            .event(SequencedEvent(seq: 5, event: .usageUpdated([:]))),
        ]
        for envelope in envelopes {
            #expect(try Self.roundTrip(envelope) == envelope)
        }
    }

    @Test func methodAndEventNames() {
        #expect(Request.agentSetSettings(SetAgentSettingsParams(agentID: Self.agentID, settings: AgentSettings())).method == "agent.setSettings")
        #expect(Event.usageUpdated([:]).name == "usage")
        #expect(Event.modelCatalogUpdated(provider: .claude, models: []).name == "modelCatalog")
    }
}
