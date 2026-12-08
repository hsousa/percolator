import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's mirror of the host's settings (#212, #307): Welcome, the `host.settings` event, `setHostSetting`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreHostSettingsTests {
    private static let settings = HostSettings(
        autoName: HostSettings.AutoName(enabled: true, model: ["apple", "haiku"], instructions: nil, references: []),
        xcslotShims: true, userShimsInstalled: false, appleModelAvailable: true
    )

    private static func welcome(_ settings: HostSettings?) throws -> Welcome {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], hostSettings: settings), seq: 0)
        return try JSONDecoder().decode(Welcome.self, from: JSONEncoder().encode(welcome))
    }

    private func connected(
        _ welcome: Welcome, joinsTopics: Bool = false, _ handler: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func theWelcomeSeedsTheSettings() async throws {
        let (store, _) = await connected(try Self.welcome(Self.settings))
        #expect(store.hostSettings == Self.settings)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anOlderDaemonLeavesThemNil() async throws {
        let (store, _) = await connected(try Self.welcome(nil))
        #expect(store.hostSettings == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func theEventReplacesThem(joinsTopics: Bool) async throws {
        let (store, link) = await connected(try Self.welcome(Self.settings), joinsTopics: joinsTopics)
        var changed = Self.settings
        changed.xcslotShims = false
        changed.autoName.model = ["haiku"]
        link.emit(1, .hostSettingsUpdated(changed))
        await waitUntil { store.hostSettings == changed }
        #expect(store.hostSettings == changed)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setHostSettingSendsTheRequestAndLeavesTheMirrorToTheEvent() async throws {
        let (store, link) = await connected(try Self.welcome(Self.settings))
        try await store.setHostSetting(HostSettingKey.poolBudget("xcode"), .int(4))
        #expect(link.intents.contains { request in
            guard case .hostSetSetting(let params) = request else { return false }
            return params == HostSettingParams(key: "xcslot.pool.xcode.budget", value: .int(4))
        })
        #expect(store.hostSettings == Self.settings)
        await store.stop()
    }

    /// `project.simulatorServices` (#1323): sends the change, returns the answer; any other answer is `unexpectedResponse`.
    @Test(.timeLimit(.minutes(1)))
    func projectSimulatorServicesSendsTheChangeAndReturnsTheAnswer() async throws {
        let state = SimulatorServicesState(
            services: [.init(id: "siri", name: "Siri", effect: "e", running: true, source: .shared, shared: true)], changed: ["siri"])
        let (store, link) = await connected(try Self.welcome(Self.settings)) { request in
            if case .projectSimulatorServices(let params) = request, params.set == ["siri": true] { return .simulatorServices(state) }
            return .accepted
        }
        let project = ProjectID(host: Fixtures.host, local: "p")
        #expect(try await store.projectSimulatorServices(project, set: ["siri": true]) == state)
        #expect(link.intents.contains { request in
            guard case .projectSimulatorServices(let params) = request else { return false }
            return params == ProjectSimulatorServicesParams(projectID: project, set: ["siri": true])
        })
        await #expect(throws: ClientError.self) { try await store.projectSimulatorServices(project, unset: ["siri"]) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedSetThrowsTheDaemonsError() async throws {
        let (store, _) = await connected(try Self.welcome(Self.settings)) { _ in
            .failure(ProtocolError(code: .invalidRequest, message: "nope isn't a host setting"))
        }
        await #expect(throws: ProtocolError.self) { try await store.setHostSetting("nope", .bool(true)) }
        #expect(store.hostSettings == Self.settings)
        await store.stop()
    }

    /// `adopt` replaces them from each Welcome: another host's values, or nil from an older daemon.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aReconnectReplacesThemFromTheNewWelcome(older: Bool) async throws {
        var other = Self.settings
        other.xcslotShims = false
        let expected = older ? nil : other
        let first = ScriptedLink(welcome: try Self.welcome(Self.settings))
        let second = ScriptedLink(welcome: try Self.welcome(expected))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.hostSettings == Self.settings }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.hostSettings == expected)
        await store.stop()
    }
}
