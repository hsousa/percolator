import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's per-provider mirror (#220): providers, model catalogs and host slash commands per provider.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProviderTests {
    static let codex: ProviderID = "codex"
    static let claudeInfo = ProviderInfo(id: .claude, displayName: "Claude Code", available: true, version: "2.1.0", effortLevels: ["low", "high"], slashCommands: true)
    static let codexInfo = ProviderInfo(id: codex, displayName: "Codex", available: false, unavailableReason: "codex not found")
    static let claudeModels = [ModelInfo(value: "opus", displayName: "Opus", effortLevels: ["low", "high"])]
    static let codexModels = [ModelInfo(value: "gpt-5", displayName: "GPT-5")]

    /// Round-trips the welcome through the wire's JSON, so the test covers what a daemon actually sends.
    private static func wire(_ welcome: Welcome) throws -> Welcome {
        try JSONDecoder().decode(Welcome.self, from: JSONEncoder().encode(welcome))
    }

    private static func welcome(
        providers: [ProviderInfo] = [claudeInfo, codexInfo],
        catalogs: [ProviderID: [ModelInfo]] = [.claude: claudeModels, codex: codexModels],
        commands: [ProviderID: [String]] = [.claude: ["compact"], codex: ["init"]],
        details: [ProviderID: [SlashCommandDetail]] = [:]
    ) throws -> Welcome {
        try wire(Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], providers: providers, modelCatalogs: catalogs, slashCommands: commands, slashCommandDetails: details), seq: 0))
    }

    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func theWelcomeSeedsEveryProvidersSlice() async throws {
        let (store, _) = await connected(try Self.welcome())
        #expect(store.providers == [Self.claudeInfo, Self.codexInfo])
        #expect(store.modelCatalogs == [.claude: Self.claudeModels, Self.codex: Self.codexModels])
        #expect(store.slashCommandsByProvider == [.claude: ["compact"], Self.codex: ["init"]])
        #expect(store.modelCatalog == Self.claudeModels)
        #expect(store.slashCommands == ["compact"])
        #expect(store.modelCatalog(for: Self.codex) == Self.codexModels)
        #expect(store.modelCatalog(for: nil) == Self.claudeModels)
        #expect(store.providerInfo(for: Self.codex) == Self.codexInfo)
        #expect(store.providerInfo(for: nil) == Self.claudeInfo)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func slashCommandsForAProviderFollowTheMirror() async throws {
        let (store, link) = await connected(try Self.welcome(commands: [.claude: ["compact"]]))
        #expect(store.slashCommands(for: nil) == ["compact"])
        #expect(store.slashCommands(for: .claude) == ["compact"])
        #expect(store.slashCommands(for: Self.codex).isEmpty)
        #expect(store.slashCommands(for: "gemini").isEmpty)
        link.emit(1, .slashCommandsUpdated(provider: Self.codex, names: ["init"]))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.slashCommands(for: Self.codex) == ["init"])
        #expect(store.slashCommands(for: nil) == ["compact"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownProviderIsUnavailable() async throws {
        let (store, _) = await connected(try Self.welcome(providers: [Self.claudeInfo]))
        let info = store.providerInfo(for: "gemini")
        #expect(info == ProviderInfo.unknown("gemini"))
        #expect(!info.available)
        // Settings are checked against Claude's built-in lists for it (nil), as the daemon does.
        #expect(store.settingsProvider(for: "gemini") == nil)
        #expect(store.settingsProvider(for: nil) == Self.claudeInfo)
        #expect(store.modelCatalog(for: "gemini").isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eachEventUpdatesOnlyItsProvidersSlice() async throws {
        let (store, link) = await connected(try Self.welcome())
        let newCodex = [ModelInfo(value: "gpt-5-mini", displayName: "GPT-5 mini")]
        link.emit(1, .modelCatalogUpdated(provider: Self.codex, models: newCodex))
        link.emit(2, .slashCommandsUpdated(provider: Self.codex, names: ["review"]))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.modelCatalogs == [.claude: Self.claudeModels, Self.codex: newCodex])
        #expect(store.slashCommandsByProvider == [.claude: ["compact"], Self.codex: ["review"]])
        #expect(store.modelCatalog == Self.claudeModels)
        #expect(store.slashCommands == ["compact"])

        let newClaude = [ModelInfo(value: "sonnet", displayName: "Sonnet")]
        link.emit(3, .modelCatalogUpdated(provider: .claude, models: newClaude))
        link.emit(4, .slashCommandsUpdated(provider: .claude, names: ["compact", "context"]))
        await waitUntil { store.lastSeq == 4 }
        #expect(store.modelCatalog == newClaude)
        #expect(store.slashCommands == ["compact", "context"])
        #expect(store.modelCatalog(for: Self.codex) == newCodex)
        #expect(store.slashCommandsByProvider[Self.codex] == ["review"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theProvidersEventReplacesTheList() async throws {
        let (store, link) = await connected(try Self.welcome())
        var codex = Self.codexInfo
        codex.available = true
        codex.unavailableReason = nil
        link.emit(1, .providersUpdated([codex]))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.providers == [codex])
        #expect(store.providerInfo(for: Self.codex).available)
        #expect(store.providerInfo(for: nil) == ProviderInfo.unknown(.claude))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectRefillsFromTheNewWelcomeAndDropsAMissingProvider() async throws {
        let first = ScriptedLink(welcome: try Self.welcome())
        let second = ScriptedLink(welcome: try Self.welcome(
            providers: [Self.claudeInfo], catalogs: [.claude: Self.claudeModels], commands: [.claude: ["compact"]]))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.providers.count == 2 }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.providers.count == 1 && store.connection == .connected(daemonVersion: "test") }
        #expect(store.providers == [Self.claudeInfo])
        #expect(store.modelCatalogs == [.claude: Self.claudeModels])
        #expect(store.slashCommandsByProvider == [.claude: ["compact"]])
        #expect(store.providerInfo(for: Self.codex) == ProviderInfo.unknown(Self.codex))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsForAnUnlistedProviderUpdateTheMirrorAndStayUnknown() async throws {
        let (store, link) = await connected(try Self.welcome(providers: [Self.claudeInfo]))
        let models = [ModelInfo(value: "g", displayName: "G")]
        link.emit(1, .modelCatalogUpdated(provider: "gemini", models: models))
        link.emit(2, .slashCommandsUpdated(provider: "gemini", names: ["go"]))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.modelCatalog(for: "gemini") == models)
        #expect(store.slashCommandsByProvider["gemini"] == ["go"])
        #expect(store.providerInfo(for: "gemini") == ProviderInfo.unknown("gemini"))
        #expect(store.providers == [Self.claudeInfo])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectWelcomeWithoutCommandsClearsAListedProvidersStaleEntry() async throws {
        let first = ScriptedLink(welcome: try Self.welcome())
        let second = ScriptedLink(welcome: try Self.welcome(commands: [.claude: ["compact"]]))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.slashCommandsByProvider[Self.codex] == ["init"] }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.slashCommandsByProvider[Self.codex] == nil && store.connection == .connected(daemonVersion: "test") }
        #expect(store.providers == [Self.claudeInfo, Self.codexInfo])
        #expect(store.slashCommandsByProvider == [.claude: ["compact"]])
        await store.stop()
    }

    static let compactDetail = SlashCommandDetail(name: "compact", description: "Compact the conversation", argumentHint: "[focus]")
    static let initDetail = SlashCommandDetail(name: "init", description: "Set up AGENTS.md")

    @Test(.timeLimit(.minutes(1)))
    func theWelcomeSeedsSlashCommandDetailsKeyedByName() async throws {
        let (store, _) = await connected(try Self.welcome(details: [.claude: [Self.compactDetail], Self.codex: [Self.initDetail]]))
        #expect(store.slashCommandDetailsByProvider == [.claude: [Self.compactDetail], Self.codex: [Self.initDetail]])
        #expect(store.slashCommandDetails(for: nil) == ["compact": Self.compactDetail])
        #expect(store.slashCommandDetails(for: .claude) == ["compact": Self.compactDetail])
        #expect(store.slashCommandDetails(for: Self.codex) == ["init": Self.initDetail])
        #expect(store.slashCommandDetails(for: "gemini").isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEventWithDetailsReplacesOnlyItsProvidersDetails() async throws {
        let (store, link) = await connected(try Self.welcome(details: [.claude: [Self.compactDetail], Self.codex: [Self.initDetail]]))
        let review = SlashCommandDetail(name: "review", description: "Review")
        link.emit(1, .slashCommandsUpdated(provider: Self.codex, names: ["review"], details: [review]))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.slashCommandDetails(for: Self.codex) == ["review": review])
        #expect(store.slashCommandDetails(for: nil) == ["compact": Self.compactDetail])
        #expect(store.slashCommands(for: Self.codex) == ["review"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEventWithoutDetailsClearsOnlyThatProvidersDetails() async throws {
        let (store, link) = await connected(try Self.welcome(details: [.claude: [Self.compactDetail], Self.codex: [Self.initDetail]]))
        link.emit(1, .slashCommandsUpdated(provider: .claude, names: ["compact", "context"], details: []))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.slashCommands == ["compact", "context"])
        #expect(store.slashCommandDetails(for: nil).isEmpty)
        #expect(store.slashCommandDetailsByProvider == [Self.codex: [Self.initDetail]])
        #expect(store.slashCommandDetails(for: Self.codex) == ["init": Self.initDetail])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func detailsForANameAbsentFromTheNamesAreKept() async throws {
        let (store, link) = await connected(try Self.welcome())
        link.emit(1, .slashCommandsUpdated(provider: Self.codex, names: ["init"], details: [Self.compactDetail]))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.slashCommandDetails(for: Self.codex) == ["compact": Self.compactDetail])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func duplicateDetailNamesDoNotTrapAndTheFirstWins() async throws {
        let first = SlashCommandDetail(name: "dup", description: "first")
        let second = SlashCommandDetail(name: "dup", description: "second")
        let (store, _) = await connected(try Self.welcome(details: [.claude: [first, second]]))
        #expect(store.slashCommandDetails(for: nil) == ["dup": first])
        await store.stop()
    }

    private func reconnect(from old: Welcome, to new: Welcome) async -> DaemonStore {
        let first = ScriptedLink(welcome: old)
        let second = ScriptedLink(welcome: new)
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectSnapshotReplacesAllDetails() async throws {
        let store = await reconnect(
            from: try Self.welcome(details: [.claude: [Self.compactDetail], Self.codex: [Self.initDetail]]),
            to: try Self.welcome(details: [.claude: [Self.compactDetail]]))
        #expect(store.slashCommandDetailsByProvider == [.claude: [Self.compactDetail]])
        #expect(store.slashCommandDetails(for: Self.codex).isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectSnapshotWithoutTheFieldClearsDetails() async throws {
        let store = await reconnect(
            from: try Self.welcome(details: [.claude: [Self.compactDetail]]),
            to: try Self.welcome())
        #expect(store.slashCommandDetailsByProvider.isEmpty)
        #expect(store.slashCommandDetails(for: nil).isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createSessionForwardsTheProvider() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("new", in: project)
        let (store, link) = await connected(try Self.welcome()) { request in
            if case .sessionCreate = request { return .sessionCreated(SessionCreated(session: session)) }
            return .accepted
        }
        _ = try await store.createSession(projectID: project.id, name: "new", workspace: .root, provider: Self.codex)
        _ = try await store.createSession(
            projectID: project.id, name: "new", workspace: .root, settings: AgentSettings(model: "opus", permissionMode: "plan"))
        let sent = link.intents.compactMap { request -> SessionCreateParams? in
            if case .sessionCreate(let params) = request { params } else { nil }
        }
        #expect(sent.map(\.provider) == [Self.codex, nil])
        // #866: the core agent's own settings ride the create.
        #expect(sent.map(\.settings) == [nil, AgentSettings(model: "opus", permissionMode: "plan")])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createSessionThrowsProviderUnavailable() async throws {
        let project = Fixtures.project()
        let refusal = ProtocolError(code: .providerUnavailable, message: "codex not found")
        let (store, _) = await connected(try Self.welcome()) { request in
            if case .sessionCreate = request { return .failure(refusal) }
            return .accepted
        }
        await #expect(throws: refusal) {
            try await store.createSession(projectID: project.id, name: "new", workspace: .root, provider: Self.codex)
        }
        #expect(store.sessions.isEmpty)
        await store.stop()
    }
}
