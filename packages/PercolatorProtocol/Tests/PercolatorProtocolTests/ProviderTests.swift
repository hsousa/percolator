import Foundation
import Testing
@testable import PercolatorProtocol

/// The provider wire types and the provider fields on existing models (#220).
@Suite(.timeLimit(.minutes(1))) struct ProviderTests {
    static let host = HostID(rawValue: "studio")
    static let date = Date(timeIntervalSince1970: 1_700_000_000)

    static func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value), options: .fragmentsAllowed)
    }

    static let codex = ProviderInfo(
        id: "codex", displayName: "Codex", available: false, unavailableReason: "codex not found", version: "0.50.0",
        permissionModes: [ModeInfo(value: "auto", label: "Auto", dangerous: false), ModeInfo(value: "full-access", label: "Full access", dangerous: true)],
        effortLevels: ["low", "high"], terminalHandoff: true, liveSettings: false, backgroundTasks: false, slashCommands: false,
        askQuestion: false, cost: false, loginNeedsCode: true, usageWindows: true
    )

    // MARK: ProviderID

    @Test func providerIDEncodesAsABareString() throws {
        #expect(try Self.json(ProviderID.claude) as? String == "claude")
        #expect(String(decoding: try PercolatorJSON.encoder().encode(ProviderID.claude), as: UTF8.self) == #""claude""#)
        #expect(try Self.decode(ProviderID.self, #""claude""#) == .claude)
    }

    @Test func anUnknownProviderIDRoundTrips() throws {
        let id: ProviderID = "from-the-future"
        #expect(try Self.roundTrip(id) == id)
        #expect(id.description == "from-the-future")
        #expect(ProviderID("codex") == ProviderID(rawValue: "codex"))
    }

    @Test func providerIDsSortByRawValue() {
        #expect([ProviderID("codex"), .claude].sorted() == [.claude, "codex"])
    }

    @Test func aProviderKeyedDictionaryEncodesAsAJSONObject() throws {
        let commands: [ProviderID: [String]] = [.claude: ["compact"], "codex": []]
        let object = try #require(try Self.json(commands) as? [String: Any])
        #expect(object.keys.sorted() == ["claude", "codex"])
        #expect(object["claude"] as? [String] == ["compact"])
        #expect(try Self.roundTrip(commands) == commands)
    }

    @Test func aProviderKeyedDictionaryRefusesAnArray() {
        // Without `CodingKeyRepresentable` a non-string key would decode from an alternating key/value array.
        #expect(throws: DecodingError.self) { try Self.decode([ProviderID: [String]].self, #"["claude",["a"]]"#) }
        #expect(throws: DecodingError.self) { try Self.decode([ProviderID: [String]].self, #""claude""#) }
    }

    // MARK: ProviderInfo

    @Test func providerInfoRoundTrips() throws {
        #expect(try Self.roundTrip(Self.codex) == Self.codex)
        #expect(Self.codex.id == "codex")
    }

    @Test func providerInfoDecodesWithOnlyItsID() throws {
        let info = try Self.decode(ProviderInfo.self, #"{"id":"codex","future":1}"#)
        #expect(info.id == "codex")
        #expect(info.displayName == "codex")
        #expect(!info.available)
        #expect(info.permissionModes.isEmpty && info.effortLevels.isEmpty)
        #expect(!info.terminalHandoff && !info.liveSettings && !info.usageWindows)
    }

    @Test func usageURLRoundTrips() throws {
        let url = try #require(URL(string: "https://example.com/usage"))
        var info = Self.codex
        info.usageURL = url
        let decoded = try Self.roundTrip(info)
        #expect(decoded == info)
        #expect(decoded.usageURL == url)
        let object = try #require(try Self.json(info) as? [String: Any])
        #expect(object["usageURL"] as? String == "https://example.com/usage")
    }

    @Test func aMissingOrNullUsageURLIsNil() throws {
        #expect(try Self.decode(ProviderInfo.self, #"{"id":"codex"}"#).usageURL == nil)
        #expect(try Self.decode(ProviderInfo.self, #"{"id":"codex","usageURL":null}"#).usageURL == nil)
        #expect(Self.codex.usageURL == nil)
    }

    @Test(arguments: ["5", "true", "[]", "{}", "\"\"", "\"not a url\"", "\"ftp://example.com/x\"", "\"https://\""])
    func aMalformedUsageURLDecodesAsNilWithoutFailingTheInfo(_ value: String) throws {
        let info = try Self.decode(ProviderInfo.self, "{\"id\":\"codex\",\"displayName\":\"Codex\",\"available\":true,\"usageURL\":\(value)}")
        #expect(info.usageURL == nil)
        #expect(info.id == "codex")
        #expect(info.displayName == "Codex")
        #expect(info.available)
    }

    @Test func modeInfoWithoutDangerousIsSafe() throws {
        #expect(try Self.decode(ModeInfo.self, #"{"value":"auto","label":"Auto"}"#) == ModeInfo(value: "auto", label: "Auto", dangerous: false))
    }

    @Test func anUnknownProviderIsUnavailable() {
        let info = ProviderInfo.unknown("nope")
        #expect(info.id == "nope")
        #expect(info.displayName == "nope")
        #expect(!info.available)
        #expect(info.unavailableReason == "Unknown provider")
        #expect(info.permissionModes.isEmpty && info.effortLevels.isEmpty)
        #expect(!info.terminalHandoff && !info.liveSettings && !info.backgroundTasks && !info.slashCommands)
        #expect(!info.askQuestion && !info.cost && !info.loginNeedsCode && !info.usageWindows)
    }

    // MARK: Agent, Project, SessionCreateParams

    @Test func anOldAgentHasNoProviderAndResolvesToClaude() throws {
        let agent = try Self.decode(Agent.self, #"{"id":"studio:a1","previousConversationIDs":[]}"#)
        #expect(agent.provider == nil)
        #expect(agent.resolvedProvider == .claude)
    }

    @Test func anAgentsProviderRoundTripsAndResolves() throws {
        let agent = Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: nil, previousConversationIDs: [], provider: "codex")
        let decoded = try Self.roundTrip(agent)
        #expect(decoded == agent)
        #expect(decoded.resolvedProvider == "codex")
        let object = try #require(try Self.json(agent) as? [String: Any])
        #expect(object["provider"] as? String == "codex")
    }

    @Test func anAgentWhoseProviderIsntAStringDecodesAsAnUnknownProvider() throws {
        // A hand-edited or garbled value must not fail the whole sessions file, nor quietly mean Claude.
        for value in ["5", "{}", "[\"claude\"]", "true"] {
            let agent = try Self.decode(Agent.self, #"{"id":"studio:a1","previousConversationIDs":[],"provider":\#(value)}"#)
            #expect(agent.provider == Agent.unreadableProvider, "\(value)")
            #expect(agent.resolvedProvider != .claude, "\(value)")
        }
        #expect(try Self.decode(Agent.self, #"{"id":"studio:a1","previousConversationIDs":[],"provider":null}"#).provider == nil)
    }

    @Test func anOldProjectsSlashCommandArrayDecodesAsClaudes() throws {
        let project = try Self.decode(Project.self, #"{"id":"studio:p1","name":"n","path":"/","isGitRepository":true,"slashCommands":["a"]}"#)
        #expect(project.slashCommands == [.claude: ["a"]])
        #expect(project.defaultProvider == nil)
    }

    @Test func aProjectsProviderFieldsRoundTripAsObjects() throws {
        let project = Project(
            id: ProjectID(host: Self.host, local: "p1"), name: "n", path: "/", isGitRepository: true,
            slashCommands: [.claude: ["compact"], "codex": ["review"]], defaultProvider: "codex"
        )
        #expect(try Self.roundTrip(project) == project)
        let object = try #require(try Self.json(project) as? [String: Any])
        #expect((object["slashCommands"] as? [String: Any])?.keys.sorted() == ["claude", "codex"])
        #expect(object["defaultProvider"] as? String == "codex")
    }

    @Test func aProjectWithoutSlashCommandsDecodesWithNone() throws {
        let project = try Self.decode(Project.self, #"{"id":"studio:p1","name":"n","path":"/","isGitRepository":true}"#)
        #expect(project.slashCommands == nil)
        let null = try Self.decode(Project.self, #"{"id":"studio:p1","name":"n","path":"/","isGitRepository":true,"slashCommands":null}"#)
        #expect(null.slashCommands == nil)
    }

    @Test func aProjectWithHostileSlashCommandsThrows() {
        for value in ["5", #""a""#, #"{"claude":"a"}"#, #"[1]"#] {
            #expect(throws: DecodingError.self) {
                try Self.decode(Project.self, #"{"id":"studio:p1","name":"n","path":"/","isGitRepository":true,"slashCommands":\#(value)}"#)
            }
        }
    }

    @Test func sessionCreateParamsCarryAProvider() throws {
        let projectID = ProjectID(host: Self.host, local: "p1")
        let params = SessionCreateParams(projectID: projectID, name: "n", workspace: nil, provider: "codex")
        #expect(try Self.roundTrip(params) == params)
        let old = try Self.decode(SessionCreateParams.self, #"{"projectID":"studio:p1","name":"n"}"#)
        #expect(old.provider == nil)
    }

    // MARK: UsageWindow, error code

    @Test func usageWindowDurationIsOptional() throws {
        let old = try Self.decode(UsageWindow.self, #"{"utilization":0.5}"#)
        #expect(old.durationMinutes == nil)
        let weekly = UsageWindow(utilization: 0.2, resetsAt: Self.date, durationMinutes: 10_080)
        #expect(try Self.roundTrip(weekly) == weekly)
    }

    @Test func providerUnavailableRoundTripsAndAnUnknownCodeIsStillInternal() throws {
        #expect(ProtocolError.Code(rawValue: "providerUnavailable") == .providerUnavailable)
        let error = ProtocolError(code: .providerUnavailable, message: "codex not found")
        #expect(try Self.roundTrip(error) == error)
        #expect(try Self.decode(ProtocolError.self, #"{"code":"providerVanished","message":"m"}"#).code == .internalError)
    }

    // MARK: Snapshot and events

    @Test func snapshotCarriesProvidersAndPerProviderCatalogsAndCommands() throws {
        let opus = ModelInfo(value: "opus", displayName: "Opus")
        let snapshot = Snapshot(
            projects: [], sessions: [], providers: [Self.codex],
            modelCatalogs: [.claude: [opus], "codex": []], slashCommands: [.claude: ["compact"]]
        )
        #expect(try Self.roundTrip(snapshot) == snapshot)
        let object = try #require(try Self.json(snapshot) as? [String: Any])
        #expect((object["modelCatalogs"] as? [String: Any])?.keys.sorted() == ["claude", "codex"])
        #expect((object["slashCommands"] as? [String: Any])?.keys.sorted() == ["claude"])
        #expect((object["providers"] as? [Any])?.count == 1)
        #expect(object["modelCatalog"] == nil)
    }

    @Test func aSnapshotWithoutTheProviderKeysDecodesEmpty() throws {
        let snapshot = try Self.decode(Snapshot.self, #"{"projects":[],"sessions":[]}"#)
        #expect(snapshot.providers.isEmpty)
        #expect(snapshot.modelCatalogs.isEmpty)
        #expect(snapshot.slashCommands.isEmpty)
    }

    @Test func aSnapshotWithAnArrayCatalogThrows() {
        #expect(throws: DecodingError.self) { try Self.decode(Snapshot.self, #"{"projects":[],"sessions":[],"modelCatalogs":[1]}"#) }
    }

    @Test func providerEventsRoundTripWithTheirWireShapes() throws {
        let opus = ModelInfo(value: "opus", displayName: "Opus")
        let events: [Event] = [
            .providersUpdated([Self.codex]),
            .modelCatalogUpdated(provider: .claude, models: [opus]),
            .slashCommandsUpdated(provider: "codex", names: ["review"]),
        ]
        for event in events {
            let envelope = Envelope.event(SequencedEvent(seq: 1, event: event))
            #expect(try Self.roundTrip(envelope) == envelope)
        }
        #expect(Event.providersUpdated([]).name == "providers")
        #expect(Event.modelCatalogUpdated(provider: .claude, models: []).name == "modelCatalog")
        #expect(Event.slashCommandsUpdated(provider: .claude, names: []).name == "slashCommands")

        let catalog = try #require(try Self.json(Envelope.event(SequencedEvent(seq: 1, event: events[1]))) as? [String: Any])
        let catalogPayload = try #require(catalog["payload"] as? [String: Any])
        #expect(catalogPayload.keys.sorted() == ["models", "provider"])
        #expect(catalogPayload["provider"] as? String == "claude")
        let commands = try #require(try Self.json(Envelope.event(SequencedEvent(seq: 1, event: events[2]))) as? [String: Any])
        let commandsPayload = try #require(commands["payload"] as? [String: Any])
        #expect(commandsPayload.keys.sorted() == ["names", "provider"])
    }

    // MARK: settings validation

    @Test func validationAgainstNoProviderIsTodaysClaudeLists() {
        for level in AgentSettings.effortLevels { #expect(AgentSettings(effort: level).validationError(for: nil) == nil) }
        for mode in AgentSettings.permissionModes { #expect(AgentSettings(permissionMode: mode).validationError(for: nil) == nil) }
        #expect(AgentSettings(permissionMode: "default").validationError(for: nil) == nil)
        #expect(AgentSettings(permissionMode: "yolo").validationError(for: nil) != nil)
        #expect(AgentSettings(effort: "extreme").validationError(for: nil) != nil)
    }

    @Test func validationAgainstAProviderUsesItsLists() {
        #expect(AgentSettings(permissionMode: "full-access").validationError(for: Self.codex) == nil)
        #expect(AgentSettings(permissionMode: "plan").validationError(for: Self.codex) == "unknown permission mode plan")
        #expect(AgentSettings(permissionMode: "default").validationError(for: Self.codex) != nil)
        #expect(AgentSettings(effort: "high").validationError(for: Self.codex) == nil)
        #expect(AgentSettings(effort: "max").validationError(for: Self.codex) == "unknown effort max")
        #expect(AgentSettings(model: " ").validationError(for: Self.codex) == "model is empty")
    }
}
