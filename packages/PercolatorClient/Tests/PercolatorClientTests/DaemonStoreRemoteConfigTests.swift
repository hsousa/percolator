import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreRemoteConfigTests {
    nonisolated static let before = RemoteStatus(enabled: false, listening: [], connections: 0)
    nonisolated static let after = RemoteStatus(enabled: true, listening: ["127.0.0.1:7777"], connections: 0, bind: ["127.0.0.1"], port: 7777)
    nonisolated static let interface = RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi", kind: .wifi)

    private func connect(_ extra: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            switch request {
            case .deviceList: .devices([])
            case .remoteStatus: .remoteStatus(Self.before)
            default: extra(request)
            }
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.remoteStatus != nil }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func configureSendsTheParamsAndStoresTheStatus() async throws {
        let params = RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"], port: 7777)
        let (store, link) = await connect { request in
            if case .remoteConfigure = request { .remoteStatus(Self.after) } else { .accepted }
        }
        try await store.configureRemote(params)
        #expect(link.requests.contains(.remoteConfigure(params)))
        #expect(store.remoteStatus == Self.after)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedConfigureThrowsAndLeavesTheStatus() async {
        let (store, _) = await connect { request in
            if case .remoteConfigure = request { .failure(ProtocolError(code: .invalidRequest, message: "bad bind")) } else { .accepted }
        }
        await #expect(throws: ProtocolError.self) { try await store.configureRemote(RemoteConfigureParams(bind: ["nope"])) }
        #expect(store.remoteStatus == Self.before)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongResultKindForConfigureThrowsAndLeavesTheStatus() async {
        let (store, _) = await connect { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.configureRemote(RemoteConfigureParams(enabled: true)) }
        #expect(store.remoteStatus == Self.before)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func configureWithoutALinkThrows() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.self) { try await store.configureRemote(RemoteConfigureParams(enabled: true)) }
        #expect(store.remoteStatus == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func loadInterfacesReturnsTheAnswer() async throws {
        let (store, link) = await connect { request in
            if case .remoteInterfaces = request { .remoteInterfaces([Self.interface]) } else { .accepted }
        }
        let list = try await store.loadInterfaces()
        #expect(list == [Self.interface])
        #expect(link.requests.contains(.remoteInterfaces))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongResultKindForInterfacesThrows() async {
        let (store, _) = await connect { _ in .accepted }
        await #expect(throws: ClientError.self) { _ = try await store.loadInterfaces() }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func loadInterfacesWithoutALinkThrows() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.self) { _ = try await store.loadInterfaces() }
    }
}
