import CryptoKit
import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DeviceRequestTests {
    private func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }

    /// The next `devicesUpdated` list on `events`.
    private func nextDevices(_ events: inout AsyncStream<SequencedEvent>.AsyncIterator) async -> [Device]? {
        while let event = await events.next() {
            if case .devicesUpdated(let list) = event.event { return list }
        }
        return nil
    }

    @Test func deviceListAnswersThePairedDevices() async throws {
        let f = try await RemoteFixture()
        #expect(await f.remote.handle(.deviceList) == .devices([]))
        let device = try await f.devices.add(name: "Phone", key: key(1))
        #expect(await f.remote.handle(.deviceList) == .devices([device.live(false)]))
        await f.finish()
    }

    @Test func revokeRemovesPublishesAndDisconnects() async throws {
        let f = try await RemoteFixture()
        let device = try await f.devices.add(name: "Phone", key: key(1))
        let kept = try await f.devices.add(name: "Pad", key: key(2))
        var events = f.hub.subscribe().makeAsyncIterator()
        let disconnected = DisconnectLog()
        f.remote.onDisconnect { id in disconnected.add(id) }

        #expect(await f.remote.handle(.deviceRevoke(id: device.id)) == .accepted)
        #expect(await f.devices.all() == [kept])
        #expect(await nextDevices(&events) == [kept.live(false)])
        #expect(disconnected.ids == [device.id])
        // Persisted.
        let reloaded = DeviceStore(file: f.temp.url.appending(path: "remote/devices.json"))
        await reloaded.load()
        #expect(await reloaded.all() == [kept])
        await f.finish()
    }

    @Test func aRemoteDeviceMayRevokeItselfAndItsConnectionCloses() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        try await peer.send(.deviceRevoke(id: device.id))
        // The answer may or may not beat the close; nothing else may arrive, and the connection must end.
        while let envelope = await peer.next() {
            if case .event = envelope { continue }
            if case .response(_, let response) = envelope { #expect(response == .accepted) }
        }
        #expect(await f.devices.all().isEmpty)
        #expect(await pollUntil { f.server.connectedDeviceIDs().isEmpty })
        await f.finish()
    }

    @Test func revokeOfAnUnknownDeviceIsNotFoundAndPublishesNothing() async throws {
        let f = try await RemoteFixture()
        _ = try await f.devices.add(name: "Phone", key: key(1))
        let disconnected = DisconnectLog()
        f.remote.onDisconnect { id in disconnected.add(id) }
        let before = f.hub.lastSeq
        guard case .failure(let error) = await f.remote.handle(.deviceRevoke(id: "d-00000000")) else {
            Issue.record("expected notFound")
            return
        }
        #expect(error.code == .notFound)
        #expect(f.hub.lastSeq == before)
        #expect(disconnected.ids.isEmpty)
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func approveEchoesTheRequestAndPublishesTheNewList() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()
        let (info, _) = try await f.remote.pairing.request(deviceName: "Phone", key: key(1), handshakeHash: Data(count: 32))
        #expect(await f.remote.handle(.pairingApprove(id: info.id)) == .pairing(info))
        let list = try #require(await nextDevices(&events))
        #expect(list.map(\.publicKey) == [key(1).base64EncodedString()])
        #expect(await f.remote.pairing.pending == nil)
        await f.finish()
    }

    @Test func denyEchoesTheRequestAndStoresNothing() async throws {
        let f = try await RemoteFixture()
        let (info, _) = try await f.remote.pairing.request(deviceName: nil, key: key(1), handshakeHash: Data(count: 32))
        #expect(await f.remote.handle(.pairingDeny(id: info.id)) == .pairing(info))
        #expect(await f.devices.all().isEmpty)
        await f.finish()
    }

    @Test func approveOrDenyOfAStaleRequestIsNotFound() async throws {
        let f = try await RemoteFixture()
        let (info, _) = try await f.remote.pairing.request(deviceName: nil, key: key(1), handshakeHash: Data(count: 32))
        for request in [Request.pairingApprove(id: "stale"), .pairingDeny(id: "stale")] {
            guard case .failure(let error) = await f.remote.handle(request) else { Issue.record("expected notFound"); continue }
            #expect(error.code == .notFound)
        }
        #expect(await f.remote.pairing.pending == info)
        try await f.remote.pairing.deny(id: info.id)
        guard case .failure(let error) = await f.remote.handle(.pairingApprove(id: info.id)) else { Issue.record("expected notFound"); return }
        #expect(error.code == .notFound)
        #expect(await f.devices.all().isEmpty)
        await f.finish()
    }

    enum PairingEnd: CaseIterable, Sendable { case approve, deny, expire }

    @Test(arguments: PairingEnd.allCases)
    func remoteStatusReportsThePendingPairingUntilItEnds(_ end: PairingEnd) async throws {
        let f = try await RemoteFixture(listening: nil)
        #expect(await f.remote.status().pendingPairing == nil)
        let (info, _) = try await f.remote.pairing.request(deviceName: "Phone", key: key(1), handshakeHash: Data(count: 32))
        #expect(await f.remote.handle(.remoteStatus) == .remoteStatus(RemoteStatus(enabled: true, listening: [], connections: 0, pendingPairing: info, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText)))
        switch end {
        case .approve: _ = await f.remote.handle(.pairingApprove(id: info.id))
        case .deny: _ = await f.remote.handle(.pairingDeny(id: info.id))
        case .expire:
            await f.clock.waitForSleepers()
            f.clock.advance(by: .seconds(120))
            let deadline = ContinuousClock.now + .seconds(5)
            while await f.remote.pairing.pending != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(await f.remote.status().pendingPairing == nil)
        await f.finish()
    }

    @Test func remoteStatusReportsEnabledAndAdoptedConnections() async throws {
        let f = try await RemoteFixture(listening: nil)
        #expect(await f.remote.handle(.remoteStatus) == .remoteStatus(RemoteStatus(enabled: true, listening: [], connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText)))
        let ticket = try #require(await f.limiter.admit(source: "a"))
        #expect(await f.limiter.authenticated(ticket))
        #expect(await f.remote.handle(.remoteStatus) == .remoteStatus(RemoteStatus(enabled: true, listening: [], connections: 1, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText)))
        let off = try await RemoteFixture(enabled: false)
        #expect(await off.remote.handle(.remoteStatus) == .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: 7777)))
        await f.finish()
        await off.finish()
    }

    @Test func otherRequestsAreNotTheServicesToAnswer() async throws {
        let f = try await RemoteFixture()
        #expect(await f.remote.handle(.accountList) == nil)
        await f.finish()
    }

    @Test func staleDeviceListsAreNotPublished() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()
        await f.store.setDevices([], revision: 5)
        await f.store.setDevices([Device(id: "d-1", name: "old", publicKey: "", addedAt: Date())], revision: 4)
        await f.store.setDevices([], revision: 5)
        await f.store.publishNotice(.projectUpserted(Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)))
        #expect(await events.next()?.event == .devicesUpdated([]))
        guard case .projectUpserted? = await events.next()?.event else { Issue.record("a stale list was published"); return }
        await f.finish()
    }

    // MARK: RequestHandler routing

    @Test func requestHandlerRoutesRemoteRequests() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let devices = DeviceStore(file: m.temp.url.appending(path: "remote/devices.json"))
        await devices.load()
        let device = try await devices.add(name: "Phone", key: key(1))
        let remote = RemoteService(hostKey: nil, devices: devices, state: m.store)
        let handler = RequestHandler(manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, remote: remote, hostID: ManagerFixture.host, gate: .test)
        #expect(await handler.handle(.deviceList) == .devices([device.live(false)]))
        #expect(await handler.handle(.remoteStatus) == .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0, invitationOnly: false, bind: [], port: 7777)))
        #expect(await handler.handle(.deviceRevoke(id: device.id)) == .accepted)
        #expect(await devices.all().isEmpty)
        await remote.shutdown()
    }

    @Test func requestHandlerWithoutRemoteReportsItOff() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let handler = RequestHandler(manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, hostID: ManagerFixture.host, gate: .test)
        #expect(await handler.handle(.remoteStatus) == .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0, invitationOnly: false)))
        for request in [Request.deviceList, .deviceRevoke(id: "d-1"), .pairingApprove(id: "x"), .pairingDeny(id: "x"), .remoteConfigure(RemoteConfigureParams(enabled: true)), .remoteInterfaces] {
            guard case .failure(let error) = await handler.handle(request) else { Issue.record("expected a failure for \(request.method)"); continue }
            #expect(error.code == .invalidRequest)
            #expect(error.message == "remote access is not available")
        }
    }
}

private final class DisconnectLog: Sendable {
    private let state = Mutex<[String]>([])
    var ids: [String] { state.withLock { $0 } }
    func add(_ id: String) { state.withLock { $0.append(id) } }
}
