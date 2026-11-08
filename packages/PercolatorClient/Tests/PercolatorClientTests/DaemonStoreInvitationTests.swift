import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreInvitationTests {
    nonisolated static let first = Invitation(id: "i-1", link: "percolator://pair?a=1", urls: ["ws://127.0.0.1:1"], hostKey: "KEY", expiresAt: Date(timeIntervalSince1970: 300))
    nonisolated static let second = Invitation(id: "i-2", link: "percolator://pair?a=2", urls: ["ws://127.0.0.1:1"], hostKey: "KEY", expiresAt: Date(timeIntervalSince1970: 600))
    nonisolated static let device = Device(id: "d-00000001", name: "iPhone", publicKey: "AAAA", addedAt: Date(timeIntervalSince1970: 0))

    nonisolated static func status(_ invitation: Invitation? = nil) -> RemoteStatus {
        RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 0, invitation: invitation, bind: ["127.0.0.1"], port: 1)
    }

    private func connect(
        status: RemoteStatus = DaemonStoreInvitationTests.status(), _ extra: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            switch request {
            case .deviceList: .devices([])
            case .remoteStatus: .remoteStatus(status)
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
    func createStoresTheInvitationAndReplacesAPreviousOne() async throws {
        let answers = Answers([Self.first, Self.second])
        let (store, link) = await connect { request in
            if case .invitationCreate = request { .invitation(answers.next()) } else { .accepted }
        }
        let one = try await store.createInvitation()
        #expect(one == Self.first && store.invitation == Self.first)
        let two = try await store.createInvitation()
        #expect(two == Self.second && store.invitation == Self.second)
        #expect(link.requests.filter { $0 == .invitationCreate }.count == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createClearsTheLastResult() async throws {
        let (store, link) = await connect(status: Self.status(Self.first)) { request in
            if case .invitationCreate = request { .invitation(Self.second) } else { .accepted }
        }
        link.emit(1, .invitationResult(InvitationResult(id: "i-1", outcome: .expired)))
        await waitUntil { store.invitationResult != nil }
        _ = try await store.createInvitation()
        #expect(store.invitationResult == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedCreateThrowsAndLeavesTheOpenInvitation() async throws {
        let (store, link) = await connect(status: Self.status(Self.first)) { request in
            if case .invitationCreate = request { .failure(ProtocolError(code: .remoteUnavailable, message: "off")) } else { .accepted }
        }
        #expect(store.invitation == Self.first)
        let error = await #expect(throws: ProtocolError.self) { _ = try await store.createInvitation() }
        #expect(error?.code == .remoteUnavailable)
        #expect(link.requests.contains(.invitationCreate))
        #expect(store.invitation == Self.first)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongResultKindForCreateThrows() async {
        let (store, _) = await connect(status: Self.status(Self.first))
        await #expect(throws: ClientError.self) { _ = try await store.createInvitation() }
        #expect(store.invitation == Self.first)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createAndCancelWithoutALinkThrow() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.self) { _ = try await store.createInvitation() }
        await #expect(throws: ClientError.self) { try await store.cancelInvitation("i-1") }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelClearsTheOpenInvitation() async throws {
        let (store, link) = await connect(status: Self.status(Self.first))
        try await store.cancelInvitation("i-1")
        #expect(link.requests.contains(.invitationCancel(id: "i-1")))
        #expect(store.invitation == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingAnotherIdLeavesTheOpenInvitation() async throws {
        let (store, _) = await connect(status: Self.status(Self.second))
        try await store.cancelInvitation("i-1")
        #expect(store.invitation == Self.second)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleCancelRethrowsNotFoundAndClearsOnlyAMatchingInvitation() async {
        let (store, _) = await connect(status: Self.status(Self.second)) { request in
            if case .invitationCancel = request { .failure(ProtocolError(code: .notFound, message: "gone")) } else { .accepted }
        }
        let stale = await #expect(throws: ProtocolError.self) { try await store.cancelInvitation("i-1") }
        #expect(stale?.code == .notFound)
        #expect(store.invitation == Self.second)
        let matching = await #expect(throws: ProtocolError.self) { try await store.cancelInvitation("i-2") }
        #expect(matching?.code == .notFound)
        #expect(store.invitation == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherFailedCancelLeavesTheInvitation() async {
        let (store, _) = await connect(status: Self.status(Self.first)) { request in
            if case .invitationCancel = request { .failure(ProtocolError(code: .internalError, message: "x")) } else { .accepted }
        }
        await #expect(throws: ProtocolError.self) { try await store.cancelInvitation("i-1") }
        #expect(store.invitation == Self.first)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResultForTheOpenIDClearsItAndIsRecorded() async {
        let (store, link) = await connect(status: Self.status(Self.first))
        let result = InvitationResult(id: "i-1", outcome: .paired, device: Self.device)
        link.emit(1, .invitationResult(result))
        await waitUntil { store.invitationResult != nil }
        #expect(store.invitationResult == result)
        #expect(store.invitation == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [InvitationOutcome.expired, .cancelled])
    func expiredAndCancelledResultsAreRecorded(outcome: InvitationOutcome) async {
        let (store, link) = await connect(status: Self.status(Self.first))
        link.emit(1, .invitationResult(InvitationResult(id: "i-1", outcome: outcome)))
        await waitUntil { store.invitationResult != nil }
        #expect(store.invitationResult?.outcome == outcome)
        #expect(store.invitationResult?.device == nil)
        #expect(store.invitation == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResultForAnOldIDIsIgnoredAndKeepsTheNewerInvitation() async {
        let (store, link) = await connect(status: Self.status(Self.second))
        link.emit(1, .invitationResult(InvitationResult(id: "i-1", outcome: .expired)))
        link.emit(2, .devicesUpdated([Self.device])) // applied after the result
        await waitUntil { store.devices == [Self.device] }
        #expect(store.invitation == Self.second)
        #expect(store.invitationResult == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResultWithNoOpenInvitationIsIgnored() async {
        let (store, link) = await connect()
        link.emit(1, .invitationResult(InvitationResult(id: "i-1", outcome: .paired, device: Self.device)))
        link.emit(2, .devicesUpdated([Self.device]))
        await waitUntil { store.devices == [Self.device] }
        #expect(store.invitationResult == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func dismissClearsTheResult() async {
        let (store, link) = await connect(status: Self.status(Self.first))
        link.emit(1, .invitationResult(InvitationResult(id: "i-1", outcome: .cancelled)))
        await waitUntil { store.invitationResult != nil }
        store.dismissInvitationResult()
        #expect(store.invitationResult == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func connectAndRefreshRecoverTheOpenInvitation() async throws {
        let (store, _) = await connect(status: Self.status(Self.first))
        #expect(store.invitation == Self.first)
        try await store.refreshRemote()
        #expect(store.invitation == Self.first)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefreshWithoutAnInvitationClearsIt() async throws {
        let (store, _) = await connect { request in
            if case .invitationCreate = request { .invitation(Self.first) } else { .accepted }
        }
        _ = try await store.createInvitation()
        try await store.refreshRemote()
        #expect(store.invitation == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func reconnectingClearsTheInvitationAndResult() async {
        func link(_ status: RemoteStatus) -> ScriptedLink {
            ScriptedLink(welcome: Fixtures.welcome()) { request in
                switch request {
                case .deviceList: .devices([])
                case .remoteStatus: .remoteStatus(status)
                default: .accepted
                }
            }
        }
        let first = link(Self.status(Self.first))
        let second = link(Self.status())
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.invitation == Self.first }
        first.emit(1, .invitationResult(InvitationResult(id: "i-1", outcome: .expired)))
        await waitUntil { store.invitationResult != nil }
        first.drop()
        gate.release()
        await waitUntil { store.invitationResult == nil && store.invitation == nil && store.remoteStatus != nil && second.requests.contains(.remoteStatus) }
        #expect(store.invitation == nil)
        #expect(store.invitationResult == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func configureAnswerReplacesTheInvitation() async throws {
        let (store, _) = await connect(status: Self.status(Self.first)) { request in
            if case .remoteConfigure = request { .remoteStatus(Self.status()) } else { .accepted }
        }
        try await store.configureRemote(RemoteConfigureParams(port: 2))
        #expect(store.invitation == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedConfigureLeavesTheInvitation() async {
        let (store, _) = await connect(status: Self.status(Self.first)) { request in
            if case .remoteConfigure = request { .failure(ProtocolError(code: .invalidRequest, message: "bad")) } else { .accepted }
        }
        await #expect(throws: ProtocolError.self) { try await store.configureRemote(RemoteConfigureParams(port: 0)) }
        #expect(store.invitation == Self.first)
        await store.stop()
    }
}

private final class Answers: Sendable {
    private let items: Mutex<[Invitation]>
    init(_ items: [Invitation]) { self.items = Mutex(items) }
    func next() -> Invitation { items.withLock { $0.isEmpty ? DaemonStoreInvitationTests.first : $0.removeFirst() } }
}
