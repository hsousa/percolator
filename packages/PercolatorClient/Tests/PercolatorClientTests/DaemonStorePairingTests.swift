import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePairingTests {
    nonisolated static let info = PairingInfo(id: "p1", code: "123456", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 120))
    nonisolated static let device = Device(id: "d-00000001", name: "iPhone", publicKey: "AAAA", addedAt: Date(timeIntervalSince1970: 0))

    /// Answers `device.list` and `remote.status` like a daemon; other requests per `extra`.
    private static func responder(
        devices: [Device] = [], status: RemoteStatus = RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 0),
        extra: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) -> @Sendable (Request) -> Response {
        { request in
            switch request {
            case .deviceList: .devices(devices)
            case .remoteStatus: .remoteStatus(status)
            default: extra(request)
            }
        }
    }

    private func connect(_ responder: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.remoteStatus != nil }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func connectingLoadsDevicesAndRemoteStatus() async {
        let status = RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 2)
        let (store, link) = await connect(Self.responder(devices: [Self.device], status: status))
        #expect(store.devices == [Self.device])
        #expect(store.remoteStatus == status)
        #expect(store.pendingPairing == nil)
        #expect(link.requests.contains(.deviceList) && link.requests.contains(.remoteStatus))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPairingRequestEventSetsPending() async {
        let (store, link) = await connect(Self.responder())
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMatchingResultClearsPending() async {
        let (store, link) = await connect(Self.responder())
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        link.emit(2, .pairingResult(PairingResult(id: "p1", outcome: .expired)))
        await waitUntil { store.pendingPairing == nil }
        #expect(store.pendingPairing == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleResultIsIgnored() async {
        let (store, link) = await connect(Self.responder())
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        link.emit(2, .pairingResult(PairingResult(id: "other", outcome: .denied)))
        link.emit(3, .devicesUpdated([Self.device])) // a later event: the stale result was applied before it
        await waitUntil { store.devices == [Self.device] }
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDevicesEventUpdatesDevices() async {
        let (store, link) = await connect(Self.responder())
        link.emit(1, .devicesUpdated([Self.device]))
        await waitUntil { store.devices == [Self.device] }
        link.emit(2, .devicesUpdated([]))
        await waitUntil { store.devices.isEmpty }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteStatusEventSetsAndReplacesRemoteStatus() async {
        let (store, link) = await connect(Self.responder())
        let first = RemoteStatus(enabled: true, listening: ["127.0.0.1:2"], connections: 1)
        let second = RemoteStatus(enabled: false, listening: [], connections: 0)
        link.emit(1, .remoteStatusUpdated(first))
        await waitUntil { store.remoteStatus == first }
        link.emit(2, .remoteStatusUpdated(second))
        await waitUntil { store.remoteStatus == second }
        #expect(store.remoteStatus == second)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStatusEventDuringARefreshIsNotOverwrittenByItsOlderAnswer() async throws {
        let answered = RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 0)
        let pushed = RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 3)
        let hold = Hold()
        let statusReads = Mutex(0)
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.responder(status: answered), beforeAnswering: { request in
            guard case .remoteStatus = request else { return }
            // The connect-time read answers at once; the next one waits while an event overtakes it.
            if statusReads.withLock({ count in count += 1; return count }) == 2 { await hold.arrive() }
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.remoteStatus == answered }
        let refresh = Task { try await store.refreshRemote() }
        await hold.arrived()
        link.emit(1, .remoteStatusUpdated(pushed))
        await waitUntil { store.remoteStatus == pushed }
        hold.release()
        try await refresh.value
        #expect(store.remoteStatus == pushed)
        try await store.refreshRemote() // a read with nothing newer still applies
        #expect(store.remoteStatus == answered)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDevicesEventDuringARefreshIsNotOverwrittenByItsOlderAnswer() async throws {
        var offline = Self.device
        offline.connected = false
        var online = Self.device
        online.connected = true
        let hold = Hold()
        let listReads = Mutex(0)
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.responder(devices: [offline]), beforeAnswering: { request in
            guard case .deviceList = request else { return }
            // The connect-time read answers at once; the next one waits while an event overtakes it.
            if listReads.withLock({ count in count += 1; return count }) == 2 { await hold.arrive() }
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.devices == [offline] }
        let refresh = Task { try await store.refreshRemote() }
        await hold.arrived()
        link.emit(1, .devicesUpdated([online]))
        await waitUntil { store.devices == [online] }
        hold.release()
        try await refresh.value
        #expect(store.devices == [online])
        try await store.refreshRemote() // a read with nothing newer still applies
        #expect(store.devices == [offline])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDevicesEventKeepsConnectedValuesUnchanged() async {
        let (store, link) = await connect(Self.responder())
        var online = Self.device
        online.connected = true
        var offline = Device(id: "d-00000002", name: "iPad", publicKey: "BBBB", addedAt: Date(timeIntervalSince1970: 0))
        offline.connected = false
        let legacy = Device(id: "d-00000003", name: "Old", publicKey: "CCCC", addedAt: Date(timeIntervalSince1970: 0))
        link.emit(1, .devicesUpdated([online, offline, legacy]))
        await waitUntil { store.devices.count == 3 }
        #expect(store.devices.map(\.connected) == [true, false, nil])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func reconnectingClearsAPushedRemoteStatus() async {
        let pushed = RemoteStatus(enabled: true, listening: ["127.0.0.1:9"], connections: 5)
        let first = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.responder())
        let second = ScriptedLink(welcome: Fixtures.welcome()) { request in
            switch request {
            case .deviceList, .remoteStatus: .failure(ProtocolError(code: .invalidRequest, message: "nope"))
            default: .accepted
            }
        }
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.remoteStatus != nil }
        first.emit(1, .remoteStatusUpdated(pushed))
        await waitUntil { store.remoteStatus == pushed }
        first.drop()
        gate.release()
        await waitUntil { store.remoteStatus == nil }
        #expect(store.remoteStatus == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func connectingPicksUpAPairingThatWasAlreadyPending() async {
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, pendingPairing: Self.info)
        let (store, _) = await connect(Self.responder(status: status))
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func reconnectingClearsAStalePendingPairingAndDevices() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.responder(devices: [Self.device]))
        let second = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.responder())
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.devices == [Self.device] }
        first.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        first.drop()
        gate.release() // banked if the reconnect delay hasn't started yet
        await waitUntil { store.pendingPairing == nil && store.devices.isEmpty && store.remoteStatus != nil && second.requests.contains(.remoteStatus) }
        #expect(store.pendingPairing == nil)
        #expect(store.devices.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailingRefreshOnConnectLeavesTheStoreConnected() async {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            switch request {
            case .deviceList, .remoteStatus: .failure(ProtocolError(code: .invalidRequest, message: "nope"))
            default: .accepted
            }
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(1, .pairingRequested(Self.info)) // events still flow after the failed refresh
        await waitUntil { store.pendingPairing != nil }
        #expect(store.connection == .connected(daemonVersion: "test"))
        #expect(store.remoteStatus == nil)
        #expect(store.devices.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaterRefreshNeverBringsBackAResolvedPairing() async throws {
        // The daemon still reports the request (an answer from before it ended); the result already cleared it.
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, pendingPairing: Self.info)
        let (store, link) = await connect(Self.responder(devices: [Self.device], status: status))
        #expect(store.pendingPairing == Self.info)
        link.emit(1, .pairingResult(PairingResult(id: "p1", outcome: .expired)))
        await waitUntil { store.pendingPairing == nil }
        try await store.refreshRemote()
        #expect(store.pendingPairing == nil)
        #expect(store.devices == [Self.device] && store.remoteStatus == status)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaterRefreshLeavesAnEventsPendingPairingAlone() async throws {
        let (store, link) = await connect(Self.responder())
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        try await store.refreshRemote() // the status reports none (answered before the request, say)
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func refreshRemoteWithoutALinkThrows() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.self) { try await store.refreshRemote() }
    }

    @Test(.timeLimit(.minutes(1)))
    func approvingSendsTheIdAndClearsPending() async throws {
        let (store, link) = await connect(Self.responder { request in
            if case .pairingApprove = request { .pairing(Self.info) } else { .accepted }
        })
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        try await store.approvePairing("p1")
        #expect(link.requests.contains(.pairingApprove(id: "p1")))
        #expect(store.pendingPairing == nil)
        #expect(store.devices.isEmpty) // the daemon's `devices` event adds the device, not the intent
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func denyingSendsTheIdAndClearsPending() async throws {
        let (store, link) = await connect(Self.responder { request in
            if case .pairingDeny = request { .pairing(Self.info) } else { .accepted }
        })
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        try await store.denyPairing("p1")
        #expect(link.requests.contains(.pairingDeny(id: "p1")))
        #expect(store.pendingPairing == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedApproveKeepsPendingAndRethrows() async {
        let (store, link) = await connect(Self.responder { request in
            if case .pairingApprove = request { .failure(ProtocolError(code: .notFound, message: "gone")) } else { .accepted }
        })
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        await #expect(throws: ProtocolError.self) { try await store.approvePairing("p1") }
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedDenyKeepsPendingAndRethrows() async {
        let (store, link) = await connect(Self.responder { request in
            if case .pairingDeny = request { .failure(ProtocolError(code: .notFound, message: "gone")) } else { .accepted }
        })
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        await #expect(throws: ProtocolError.self) { try await store.denyPairing("p1") }
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func approvingAStaleIdLeavesTheCurrentPendingAlone() async throws {
        let (store, link) = await connect(Self.responder { request in
            if case .pairingApprove = request { .pairing(Self.info) } else { .accepted }
        })
        link.emit(1, .pairingRequested(Self.info))
        await waitUntil { store.pendingPairing != nil }
        try await store.approvePairing("old")
        #expect(store.pendingPairing == Self.info)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func revokingSendsTheIdAndLeavesDevicesToTheEvent() async throws {
        let (store, link) = await connect(Self.responder(devices: [Self.device]))
        try await store.revokeDevice(Self.device.id)
        #expect(link.requests.contains(.deviceRevoke(id: Self.device.id)))
        #expect(store.devices == [Self.device])
        link.emit(1, .devicesUpdated([]))
        await waitUntil { store.devices.isEmpty }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func revokingAnUnknownDeviceThrows() async {
        let (store, _) = await connect(Self.responder { request in
            if case .deviceRevoke = request { .failure(ProtocolError(code: .notFound, message: "no such device")) } else { .accepted }
        })
        await #expect(throws: ProtocolError.self) { try await store.revokeDevice("d-ffffffff") }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefreshThatNeverAnswersDoesNotStallEvents() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.responder(), beforeAnswering: { request in
            if case .deviceList = request { try? await Task.sleep(for: .seconds(3600)) } // cancelled by the timeout
        })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, remoteRefreshTimeout: .milliseconds(50))
        store.start()
        link.emit(1, .devicesUpdated([Self.device]))
        await waitUntil { store.devices == [Self.device] }
        #expect(store.connection == .connected(daemonVersion: "test"))
        #expect(store.remoteStatus == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPartiallyFailedRefreshLeavesBothFieldsUntouched() async throws {
        let failing = Mutex<String?>(nil)
        let first = RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 0)
        let second = RemoteStatus(enabled: true, listening: ["127.0.0.1:1"], connections: 5)
        let other = Device(id: "d-00000002", name: "iPad", publicKey: "BBBB", addedAt: Date(timeIntervalSince1970: 0))
        let phase = Mutex(0)
        let (store, _) = await connect { request in
            let changed = phase.withLock { $0 } > 0
            switch request {
            case .deviceList:
                if failing.withLock({ $0 }) == "devices" { return .failure(ProtocolError(code: .internalError, message: "no")) }
                return .devices(changed ? [Self.device, other] : [Self.device])
            case .remoteStatus:
                if failing.withLock({ $0 }) == "status" { return .failure(ProtocolError(code: .internalError, message: "no")) }
                return .remoteStatus(changed ? second : first)
            default: return .accepted
            }
        }
        #expect(store.devices == [Self.device] && store.remoteStatus == first)
        phase.withLock { $0 = 1 }

        failing.withLock { $0 = "status" }
        await #expect(throws: ProtocolError.self) { try await store.refreshRemote() }
        #expect(store.devices == [Self.device] && store.remoteStatus == first)

        failing.withLock { $0 = "devices" }
        await #expect(throws: ProtocolError.self) { try await store.refreshRemote() }
        #expect(store.devices == [Self.device] && store.remoteStatus == first)

        failing.withLock { $0 = nil }
        try await store.refreshRemote()
        #expect(store.devices == [Self.device, other] && store.remoteStatus == second)
        await store.stop()
    }
}
