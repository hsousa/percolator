import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSimulatorTests {
    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func openAndSetDeviceSendTheirRequests() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = SimulatorTabID(host: Fixtures.host, local: "t")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .simulatorOpenTab: .simulatorTab(tab)
            case .simulatorSetTabDevice: .accepted
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        #expect(try await store.openSimulatorTab(session: session.id, udid: "U1", region: .side) == tab)
        try await store.setSimulatorTabDevice(tab, udid: "U2", session: session.id)
        #expect(link.intents == [
            .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session.id, udid: "U1", region: .side)),
            .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session.id, tabID: tab, udid: "U2")),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalIsThrown() async {
        let project = Fixtures.project()
        let refusal = ProtocolError(code: .notFound, message: "No such session")
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { _ in .failure(refusal) }
        let session = SessionID(host: Fixtures.host, local: "x")
        await #expect(throws: refusal) {
            try await store.openSimulatorTab(session: session, udid: nil, region: nil)
        }
        await #expect(throws: refusal) {
            try await store.setSimulatorTabDevice(SimulatorTabID(host: Fixtures.host, local: "t"), udid: "U", session: session)
        }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnexpectedAnswerThrows() async {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { _ in .accepted }
        await #expect(throws: ClientError.self) {
            try await store.openSimulatorTab(session: SessionID(host: Fixtures.host, local: "x"), udid: nil, region: nil)
        }
        await store.stop()
    }
}
