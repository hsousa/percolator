import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePushTests {
    static let params = PushRegisterParams(
        relay: "https://push.butitworks.com", id: "dev-1", key: Data(repeating: 7, count: 32).base64EncodedString(),
        kinds: [.waiting, .finished])

    static func pushRequests(_ link: ScriptedLink) -> [Request] {
        link.requests.filter {
            switch $0 {
            case .pushRegister, .pushUnregister: true
            default: false
            }
        }
    }

    private func connected(_ link: ScriptedLink, connector: ScriptedConnector = ScriptedConnector(), gate: SleepGate = SleepGate(),
                           wanted: PushWanted? = nil) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        if let wanted { store.setPush(wanted) }
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.pushSettled()
        return store
    }

    @Test func nothingIsSentUntilAWishIsSet() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link)
        #expect(Self.pushRequests(link).isEmpty)
        #expect(store.pushState == .off)
        await store.stop()
    }

    @Test func registersOnConnectAndOnChangeOnly() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link, wanted: .on(Self.params))
        #expect(Self.pushRequests(link) == [.pushRegister(Self.params)])
        #expect(store.pushState == .registered)
        // The same wish again: nothing sent.
        store.setPush(.on(Self.params))
        await store.pushSettled()
        #expect(Self.pushRequests(link).count == 1)
        var muted = Self.params
        muted.muted = true
        store.setPush(.on(muted))
        await store.pushSettled()
        #expect(Self.pushRequests(link) == [.pushRegister(Self.params), .pushRegister(muted)])
        store.setPush(.off)
        #expect(store.pushState == .off)
        await store.pushSettled()
        #expect(Self.pushRequests(link).last == .pushUnregister)
        await store.stop()
    }

    @Test func reRegistersOnEveryConnect() async {
        let first = ScriptedLink(welcome: Fixtures.welcome())
        let second = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate, wanted: .on(Self.params))
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.pushSettled()
        #expect(Self.pushRequests(second) == [.pushRegister(Self.params)])
        await store.stop()
    }

    @Test func offSendsUnregisterOncePerLink() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link, wanted: .off)
        store.setPush(.unknown)
        store.setPush(.off)
        await store.pushSettled()
        #expect(Self.pushRequests(link) == [.pushUnregister])
        await store.stop()
    }

    @Test func aRelayRefusalShowsAndIsNotRetriedOnTheSameLink() async {
        let refusal = ProtocolError(code: .pushRelayNotAllowed, message: "This host doesn't push through https://push.butitworks.com.")
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .pushRegister = request { return .failure(refusal) }
            return .accepted
        })
        let store = await connected(link, wanted: .on(Self.params))
        #expect(store.pushState == .relayRefused(refusal.message))
        // A settings change tries again; the refusal shows until the host answers.
        var other = Self.params
        other.kinds = [.waiting]
        store.setPush(.on(other))
        #expect(store.pushState == .relayRefused(refusal.message))
        await store.pushSettled()
        #expect(Self.pushRequests(link).count == 2)
        await store.stop()
    }

    @Test func otherFailuresShowTheirMessage() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .pushRegister = request { return .failure(ProtocolError(code: .invalidRequest, message: "bad key")) }
            return .accepted
        })
        let store = await connected(link, wanted: .on(Self.params))
        #expect(store.pushState == .failed("bad key"))
        #expect(store.pushState.isProblem)
        await store.stop()
    }

    @Test func aWishSetWhileDisconnectedIsPendingThenSentOnConnect() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.setPush(.on(Self.params))
        #expect(store.pushState == .pending)
        await store.pushSettled()
        connector.enqueue(link)
        store.start()
        await waitUntil { store.pushState == .registered }
        #expect(Self.pushRequests(link) == [.pushRegister(Self.params)])
        await store.stop()
    }

    @Test func anUnexpectedAnswerIsAFailure() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .pushRegister = request { return .sidebarLayout(.empty) }
            return .accepted
        })
        let store = await connected(link, wanted: .on(Self.params))
        #expect(store.pushState == .failed(ClientError.unexpectedResponse.localizedDescription))
        await store.stop()
    }

    /// A register lost with its link is sent again on the next one (and its answer isn't awaited on the dead one).
    @Test func aRegisterLostWithTheLinkIsSentOnTheNext() async {
        let hold = Hold()
        let first = ScriptedLink(welcome: Fixtures.welcome(), beforeAnswering: { request in
            if case .pushRegister = request { await hold.arrive() }
        }, throwsAfterDrop: true)
        let second = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        connector.enqueue(first)
        connector.enqueue(second)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.setPush(.on(Self.params))
        store.start()
        await hold.arrived()
        first.drop()
        hold.release()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        #expect(store.pushState == .pending)
        gate.release()
        await waitUntil { store.pushState == .registered }
        #expect(Self.pushRequests(second) == [.pushRegister(Self.params)])
        await store.stop()
    }
}
