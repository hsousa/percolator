import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Live device state (#182): `Device.connected` in `device.list` and the `devices` event, and the pushed `remote.status`.
@Suite(.timeLimit(.minutes(1))) struct ConnectedDevicesTests {
    private typealias Events = AsyncStream<SequencedEvent>.AsyncIterator

    private static let marker = Project(
        id: ProjectID(host: HostID(rawValue: "t"), local: "marker"), name: "marker", path: "/marker", isGitRepository: false
    )

    /// The next event `match` picks, skipping the others; nil once the stream ends.
    private func next<T>(_ events: inout Events, _ match: (Event) -> T?) async -> T? {
        while let event = await events.next() {
            if let picked = match(event.event) { return picked }
        }
        return nil
    }

    private func nextDevices(_ events: inout Events) async -> [Device]? {
        await next(&events) { if case .devicesUpdated(let list) = $0 { list } else { nil } }
    }

    private func nextStatus(_ events: inout Events) async -> RemoteStatus? {
        await next(&events) { if case .remoteStatusUpdated(let status) = $0 { status } else { nil } }
    }

    /// Every event up to a marker published now (after the coordinators' queued notices).
    private func drain(_ events: inout Events, _ f: RemoteFixture) async -> [Event] {
        await f.remote.pairing.drainNotices()
        await f.remote.invitations?.drainNotices()
        await f.store.publishNotice(.projectUpserted(Self.marker))
        var seen: [Event] = []
        while let event = await events.next() {
            if event.event == .projectUpserted(Self.marker) { break }
            seen.append(event.event)
        }
        return seen
    }

    private func statuses(_ events: [Event]) -> [RemoteStatus] {
        events.compactMap { if case .remoteStatusUpdated(let status) = $0 { status } else { nil } }
    }

    private func deviceList(_ f: RemoteFixture) async -> [Device] {
        guard case .devices(let list)? = await f.remote.handle(.deviceList) else { return [] }
        return list
    }

    /// A paired device connected remotely (said hello).
    private func connect(_ f: RemoteFixture, key: Curve25519.KeyAgreement.PrivateKey) async throws -> (Peer, SecureTransport) {
        let (peer, secure, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        return (peer, secure)
    }

    // MARK: Connected

    @Test func aConnectingDeviceIsPublishedConnected() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        #expect(await deviceList(f).map(\.connected) == [false])
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await connect(f, key: key)
        let list = try #require(await nextDevices(&events))
        #expect(list.map(\.id) == [device.id])
        #expect(list.first?.connected == true)
        #expect(list.first?.lastSeen != nil)
        let status = try #require(await nextStatus(&events))
        #expect(status.connections == 1)
        #expect(await deviceList(f).map(\.connected) == [true])
        #expect(f.server.connectedDeviceIDs() == [device.id])
        await f.finish()
    }

    /// #433: the kind a device says hello as is recorded (and published, and saved), and follows the device's latest hello.
    @Test func aConnectingDeviceRecordsTheKindItSaysHelloAs() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key, kind: nil)
        #expect(await deviceList(f).first?.kind == nil)
        let (peer, secure, _) = try await f.remoteClient(key: key)
        try await peer.hello(kind: .ios)
        #expect(await deviceList(f).first?.kind == .ios)
        #expect(await f.remote.devices.all().first { $0.id == device.id }?.kind == .ios)
        secure.cancel()
        let (again, _, _) = try await f.remoteClient(key: key)
        try await again.hello(kind: .mac)
        #expect(await deviceList(f).first?.kind == .mac)
        await f.finish()
    }

    @Test func aDisconnectingDeviceIsPublishedDisconnected() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        var events = f.hub.subscribe().makeAsyncIterator()
        let (_, secure) = try await connect(f, key: key)
        #expect(await nextDevices(&events)?.first?.connected == true)
        #expect(await nextStatus(&events)?.connections == 1)
        secure.cancel()
        #expect(await nextDevices(&events)?.first?.connected == false)
        // The status is published once the limiter has let the connection go.
        #expect(await nextStatus(&events)?.connections == 0)
        #expect(await deviceList(f).map(\.connected) == [false])
        #expect(f.server.connectedDeviceIDs().isEmpty)
        await f.finish()
    }

    @Test func aDeviceStaysConnectedUntilItsLastConnectionEnds() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        var events = f.hub.subscribe().makeAsyncIterator()
        let (_, first) = try await connect(f, key: key)
        #expect(await nextStatus(&events)?.connections == 1)
        let (_, second) = try await connect(f, key: key)
        #expect(await nextStatus(&events)?.connections == 2)
        first.cancel()
        // Still connected: no device list goes out, only the count changes.
        var seen: [Event] = []
        while let event = await events.next()?.event {
            seen.append(event)
            if case .remoteStatusUpdated(let status) = event, status.connections == 1 { break }
        }
        #expect(!seen.contains { if case .devicesUpdated = $0 { true } else { false } })
        #expect(await deviceList(f).map(\.connected) == [true])
        second.cancel()
        #expect(await nextDevices(&events)?.first?.connected == false)
        #expect(await nextStatus(&events)?.connections == 0)
        await f.finish()
    }

    @Test func revokingAConnectedDeviceEndsWithItGoneAndNoConnections() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        var events = f.hub.subscribe().makeAsyncIterator()
        let (peer, _) = try await connect(f, key: key)
        #expect(await nextStatus(&events)?.connections == 1)
        #expect(await f.remote.handle(.deviceRevoke(id: device.id)) == .accepted)
        #expect(await peer.closes())
        var lastDevices: [Device]?
        while let event = await events.next()?.event {
            if case .devicesUpdated(let list) = event { lastDevices = list }
            if case .remoteStatusUpdated(let status) = event, status.connections == 0 { break }
        }
        #expect(lastDevices == [])
        // Nothing more about it follows.
        let after = await drain(&events, f)
        #expect(after.isEmpty)
        #expect(f.server.connectedDeviceIDs().isEmpty)
        await f.finish()
    }

    @Test func stoppingTheServerPublishesNothingAndDoesNotCrash() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await connect(f, key: key)
        #expect(await nextStatus(&events)?.connections == 1)
        await f.server.stop()
        #expect(f.server.connectedDeviceIDs().isEmpty)
        // `stop()` unregisters the connections itself: their ends publish nothing into a daemon going away.
        #expect(await drain(&events, f).isEmpty)
        await f.remote.shutdown()
        f.temp.remove()
    }

    // MARK: Device.isCurrent

    @Test func markCurrentMarksOnlyTheMatchingDevice() {
        let a = Device(id: "d-a", name: "A", publicKey: "k", addedAt: Date(timeIntervalSince1970: 1))
        let b = Device(id: "d-b", name: "B", publicKey: "k", addedAt: Date(timeIntervalSince1970: 2), isCurrent: true)
        #expect(DaemonServer.markCurrent([a, b], deviceID: "d-a").map(\.isCurrent) == [true, nil])
        #expect(DaemonServer.markCurrent([a, b], deviceID: nil).map(\.isCurrent) == [nil, nil])
        #expect(DaemonServer.markCurrent([a, b], deviceID: "d-x").map(\.isCurrent) == [nil, nil])
    }

    @Test func deviceListMarksOnlyTheRequestingRemoteDevice() async throws {
        let f = try await RemoteFixture()
        let keyA = Curve25519.KeyAgreement.PrivateKey()
        let keyB = Curve25519.KeyAgreement.PrivateKey()
        let a = try await f.pair(keyA, name: "A")
        let b = try await f.pair(keyB, name: "B")
        let (peerA, _) = try await connect(f, key: keyA)
        let (peerB, _) = try await connect(f, key: keyB)
        let local = try await f.local()
        func current(_ response: Response) -> [String: Bool?] {
            guard case .devices(let list) = response else { return [:] }
            return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.isCurrent) })
        }
        #expect(current(try await peerA.request(.deviceList)) == [a.id: true, b.id: nil])
        #expect(current(try await peerB.request(.deviceList)) == [a.id: nil, b.id: true])
        #expect(current(try await local.request(.deviceList)) == [a.id: nil, b.id: nil])
        await f.finish()
    }

    @Test func pushedDeviceListsAreMarkedPerConnection() async throws {
        let f = try await RemoteFixture()
        let keyA = Curve25519.KeyAgreement.PrivateKey()
        let keyB = Curve25519.KeyAgreement.PrivateKey()
        let a = try await f.pair(keyA, name: "A")
        let b = try await f.pair(keyB, name: "B")
        let (peerA, _) = try await connect(f, key: keyA)
        let (peerB, _) = try await connect(f, key: keyB)
        let local = try await f.local()
        await f.store.publishNotice(.devicesUpdated([a, b]))
        func marks(_ peer: Peer) async throws -> [Bool?] {
            while true {
                if case .devicesUpdated(let list) = try await peer.event() { return list.map(\.isCurrent) }
            }
        }
        #expect(try await marks(peerA) == [true, nil])
        #expect(try await marks(peerB) == [nil, true])
        #expect(try await marks(local) == [nil, nil])
        await f.finish()
    }

    // MARK: Who sees remote.status

    @Test func remoteStatusEventsReachRemoteConnectionsToo() async throws {
        let status = RemoteStatus(enabled: true, listening: [], connections: 0)
        #expect(!DaemonServer.isLocalOnly(.remoteStatusUpdated(status)))
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _) = try await connect(f, key: key)
        let local = try await f.local()
        _ = try await f.invite()
        await f.store.publishNotice(.projectUpserted(Self.marker))
        // Both connections get the status the invitation published, link included.
        for peer in [remote, local] {
            guard case .remoteStatusUpdated(let pushed) = try await peer.event(includingStatus: true) else {
                Issue.record("expected remote.status")
                return
            }
            #expect(pushed.invitation != nil)
            #expect(try await peer.event() == .projectUpserted(Self.marker))
        }
        await f.finish()
    }

    // MARK: Host key

    @Test func hostKeyIsAbsentBeforeEnableAndPresentAfter() async throws {
        let f = try await RemoteFixture(enabled: false)
        #expect(await f.remote.status().hostKey == nil)
        guard case .remoteStatus(let status) = await f.configure(RemoteConfigureParams(enabled: true)) else {
            Issue.record("expected a status")
            return
        }
        let created = try HostKeyStore.loadOrCreate(at: f.hostKeyFile)
        #expect(status.hostKey == created.publicKey.rawRepresentation.base64URL)
        #expect(await f.remote.status().hostKey == status.hostKey)
        // Turned off again, the key stays loaded and reported.
        guard case .remoteStatus(let off) = await f.configure(RemoteConfigureParams(enabled: false)) else {
            Issue.record("expected a status")
            return
        }
        #expect(off.hostKey == status.hostKey)
        await f.finish()
    }

    @Test func hostKeyIsThePublicKeyNeverThePrivateOne() async throws {
        let f = try await RemoteFixture()
        let reported = await f.remote.status().hostKey
        #expect(reported == f.hostKey.publicKey.rawRepresentation.base64URL)
        #expect(reported != f.hostKey.rawRepresentation.base64URL)
        await f.finish()
    }

    // MARK: When remote.status is published

    @Test func configureAndInvitationsEachPublishOneStatus() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()

        _ = await f.configure(RemoteConfigureParams(invitationOnly: true))
        let configured = statuses(await drain(&events, f))
        #expect(configured.map(\.invitationOnly) == [true])

        let (invitation, _) = try await f.invite()
        let created = statuses(await drain(&events, f))
        #expect(created.map(\.invitation) == [invitation])

        #expect(await f.remote.handle(.invitationCancel(id: invitation.id)) == .accepted)
        let cancelled = await drain(&events, f)
        #expect(statuses(cancelled).count == 1)
        #expect(statuses(cancelled).first?.invitation == nil)

        // Nothing changed: nothing is published.
        await f.remote.publishStatus()
        #expect(await drain(&events, f).isEmpty)
        await f.finish()
    }

    @Test func anExpiringInvitationPublishesTheStatus() async throws {
        let f = try await RemoteFixture(invitationLifetime: .seconds(60))
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await f.invite()
        #expect(await nextStatus(&events)?.invitation != nil)
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(60))
        #expect(await nextStatus(&events)?.invitation == nil)
        await f.finish()
    }

    @Test func pairingRequestsAndTheirEndPublishTheStatus() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()
        let (info, _) = try await f.remote.pairing.request(deviceName: "Phone", key: Data(repeating: 1, count: 32), handshakeHash: Data(count: 32))
        #expect(await nextStatus(&events)?.pendingPairing == info)
        #expect(await f.remote.handle(.pairingDeny(id: info.id)) == .pairing(info))
        #expect(await nextStatus(&events)?.pendingPairing == nil)
        #expect(statuses(await drain(&events, f)).isEmpty)
        await f.finish()
    }

    @Test func approvingAPairingPublishesTheStatusWithoutIt() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()
        let (info, _) = try await f.remote.pairing.request(deviceName: "Phone", key: Data(repeating: 1, count: 32), handshakeHash: Data(count: 32))
        #expect(await nextStatus(&events)?.pendingPairing == info)
        #expect(await f.remote.handle(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(await nextStatus(&events)?.pendingPairing == nil)
        await f.finish()
    }

    @Test func aListenerChangePublishesTheStatus() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()
        await f.remote.recordListener(listening: [], failure: "port in use", sequence: 2)
        #expect(await nextStatus(&events)?.failure == "port in use")
        // A stale snapshot is dropped and publishes nothing.
        await f.remote.recordListener(listening: ["127.0.0.1:7777"], failure: nil, sequence: 1)
        #expect(statuses(await drain(&events, f)).isEmpty)
        await f.finish()
    }

    // MARK: Never stored

    @Test func devicesFileNeverCarriesConnected() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await connect(f, key: key)
        #expect(await nextDevices(&events)?.first?.connected == true)
        // A save while the device is connected.
        try await f.pair(Curve25519.KeyAgreement.PrivateKey(), name: "Pad")
        let file = f.temp.url.appending(path: "remote/devices.json")
        let data = try Data(contentsOf: file)
        #expect(!String(decoding: data, as: UTF8.self).contains("connected"))
        #expect(await f.devices.all().allSatisfy { $0.connected == nil })
        await f.finish()
    }

    @Test func aDevicesFileThatCarriesConnectedLoadsWithoutIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "devices.json")
        let device = Device(id: "d-00000001", name: "Phone", publicKey: Data(repeating: 1, count: 32).base64EncodedString(), addedAt: Date(timeIntervalSince1970: 1_800_000_000), connected: true)
        struct Stored: Encodable { var version: Int; var devices: [Device] }
        try PercolatorJSON.encoder().encode(Stored(version: 1, devices: [device])).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        #expect(await store.all().map(\.connected) == [nil])
        #expect(await store.listing(connected: { [] }).devices.map(\.connected) == [false])
    }

    @Test func aChangeInWhoIsConnectedBumpsTheRevision() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = DeviceStore(file: temp.url.appending(path: "devices.json"))
        await store.load()
        let device = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        let start = await store.listing(connected: { [] }).revision
        // An id that isn't a paired device changes nothing.
        #expect(await store.listing(connected: { ["d-ffffffff"] }).revision == start)
        let connected = await store.listing(connected: { [device.id] })
        #expect(connected.revision == start + 1)
        #expect(connected.devices.map(\.connected) == [true])
        #expect(await store.listing(connected: { [device.id] }).revision == start + 1)
        #expect(await store.listing(connected: { [] }).revision == start + 2)
        // The plain listing is what is stored.
        #expect(await store.listing().devices.map(\.connected) == [nil])
    }

    @Test func removingAConnectedDeviceBumpsTheRevisionOnce() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = DeviceStore(file: temp.url.appending(path: "devices.json"))
        await store.load()
        let device = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        _ = await store.listing(connected: { [device.id] })
        _ = try await store.remove(id: device.id)
        let afterRemove = await store.revision
        // Its connection may outlive the removal for a moment; the removal already counted, so nothing changes again.
        #expect(await store.listing(connected: { [device.id] }).revision == afterRemove)
        #expect(await store.listing(connected: { [] }).revision == afterRemove)
    }
}
