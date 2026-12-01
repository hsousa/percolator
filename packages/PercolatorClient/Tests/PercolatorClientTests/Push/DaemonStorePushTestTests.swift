import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `push.test` from a client, and this device's push status as the host lists it (#1131).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePushTestTests {
    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func aTestAsksForTheDeviceAndAnswersItsResults() async throws {
        let results = [PushTestResult(deviceID: "d-1", outcome: .relayError, error: "HTTP 500")]
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .pushTest = request { return .pushTest(results) }
            return .accepted
        })
        let store = await connected(link)
        #expect(try await store.sendPushTest(deviceID: "d-1") == results)
        #expect(link.requests.contains(.pushTest(PushTestParams(deviceID: "d-1"))))
        await store.stop()
    }

    @Test func aRefusedTestThrowsTheHostsError() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .pushTest = request { return .failure(ProtocolError(code: .notFound, message: "This device isn't paired.")) }
            return .accepted
        })
        let store = await connected(link)
        await #expect(throws: ProtocolError.self) { try await store.sendPushTest(deviceID: "d-9") }
        await store.stop()
    }

    @Test func anotherAnswerIsUnexpected() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { _ in .accepted })
        let store = await connected(link)
        await #expect(throws: ClientError.self) { try await store.sendPushTest(deviceID: nil) }
        await store.stop()
    }

    @Test func theCurrentDevicesPushIsTheOneTheHostMarks() async throws {
        let push = DevicePush(registered: true, kinds: [.waiting], muted: false, lastResult: .ok)
        let other = Device(id: "d-2", name: "Pad", publicKey: "k2", addedAt: .distantPast, push: DevicePush(registered: false, kinds: [], muted: false))
        let mine = {
            var device = Device(id: "d-1", name: "Phone", publicKey: "k1", addedAt: .distantPast, push: push)
            device.isCurrent = true
            return device
        }()
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            switch request {
            case .deviceList: return .devices([other, mine])
            case .remoteStatus: return .remoteStatus(RemoteStatus(enabled: true, listening: [], failure: nil, connections: 1))
            default: return .accepted
            }
        })
        let store = await connected(link)
        try await store.refreshRemote()
        #expect(store.currentDevice?.id == "d-1")
        #expect(store.currentDevice?.push == push)
        await store.stop()
    }
}
