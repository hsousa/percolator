import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

/// `push.register`/`push.unregister` (#1125, ADR 0033): storage on the paired device's row, the relay allowlist, who may
/// send them, and the key never leaving the daemon.
@Suite(.timeLimit(.minutes(1))) struct PushRegistrationTests {
    private static let keyBytes = Data((0..<32).map { UInt8($0) })
    private static let key = keyBytes.base64EncodedString()
    private static let relayID = "relayDevice0123456789abcdef"

    private func params(
        relay: String = PushRelay.defaultOrigin, id: String = relayID, key: String = key, kinds: [NotificationKind] = [.waiting, .finished],
        muted: Bool = false
    ) -> PushRegisterParams {
        PushRegisterParams(relay: relay, id: id, key: key, kinds: kinds, muted: muted)
    }

    private func registration(kinds: [NotificationKind] = [.waiting], muted: Bool = false, id: String = relayID) -> PushRegistration {
        PushRegistration(relay: PushRelay.defaultOrigin, id: id, key: Self.keyBytes, kinds: kinds, muted: muted, registeredAt: .distantPast)
    }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    /// No trace of the secret parts: the key (base64 and raw-as-text), the relay device id.
    private func expectNoSecrets(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!text.contains(Self.key), sourceLocation: sourceLocation)
        #expect(!text.contains(Self.relayID), sourceLocation: sourceLocation)
        #expect(!text.contains("pushRegistration"), sourceLocation: sourceLocation)
    }

    // MARK: - DeviceStore

    @Test func registerStoresReplacesAndSurvivesARestart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let database = try testDatabase(in: temp.url)
        let store = DeviceStore(database: database, now: { Date(timeIntervalSince1970: 1_000.7) })
        await store.load()
        let device = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        let start = await store.revision

        #expect(try await store.registerPush(registration(), id: device.id))
        #expect(await store.revision == start + 1)
        #expect(await store.pushRegistration(id: device.id)?.registeredAt == Date(timeIntervalSince1970: 1_000))
        #expect(await store.listing().devices.first?.push == DevicePush(registered: true, kinds: [.waiting], muted: false))
        // Same visible status (only the relay id changed): saved, no revision bump.
        #expect(try await !store.registerPush(registration(id: "other"), id: device.id))
        #expect(await store.revision == start + 1)
        #expect(await store.pushRegistration(id: device.id)?.id == "other")
        // Replaced.
        #expect(try await store.registerPush(registration(kinds: [.stopped], muted: true), id: device.id))
        #expect(await store.listing(connected: { [] }).devices.first?.push == DevicePush(registered: true, kinds: [.stopped], muted: true))
        #expect(await store.all().first?.push == nil, "the stored device never carries the status")

        let row = try #require(try storedRows(database, .device)[device.id])
        #expect(row.contains("pushRegistration"))
        #expect(!row.contains(#""push":"#), "the derived status isn't stored")

        let reloaded = DeviceStore(database: try testDatabase(in: temp.url))
        await reloaded.load()
        let kept = await reloaded.pushRegistration(id: device.id)
        #expect(kept == PushRegistration(
            relay: PushRelay.defaultOrigin, id: Self.relayID, key: Self.keyBytes, kinds: [.stopped], muted: true,
            registeredAt: Date(timeIntervalSince1970: 1_000)
        ))
        #expect(await reloaded.all() == [device])
    }

    @Test func registerForAnUnknownDeviceIsNotFound() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = DeviceStore(database: try testDatabase(in: temp.url))
        await store.load()
        await #expect(throws: ProtocolError.self) { try await store.registerPush(registration(), id: "d-00000000") }
        #expect(await store.pushRegistration(id: "d-00000000") == nil)
    }

    @Test func unregisterAndRemoveDropTheRegistration() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let database = try testDatabase(in: temp.url)
        let store = DeviceStore(database: database)
        await store.load()
        let phone = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        let pad = try await store.add(name: "Pad", key: Data(repeating: 2, count: 32))
        _ = try await store.registerPush(registration(), id: phone.id)
        _ = try await store.registerPush(registration(), id: pad.id)

        let revision = await store.revision
        #expect(try await store.unregisterPush(id: phone.id))
        #expect(await store.revision == revision + 1)
        #expect(try await !store.unregisterPush(id: phone.id), "nothing left to drop")
        #expect(await store.revision == revision + 1)
        #expect(await store.pushRegistration(id: phone.id) == nil)

        _ = try await store.remove(id: pad.id)
        #expect(await store.pushRegistration(id: pad.id) == nil)

        let reloaded = DeviceStore(database: try testDatabase(in: temp.url))
        await reloaded.load()
        #expect(await reloaded.pushRegistration(id: phone.id) == nil)
        #expect(await reloaded.listing().devices.map(\.push) == [nil])
        // Re-pairing never brings an old registration back.
        let again = try await reloaded.add(name: "Pad", key: Data(repeating: 2, count: 32))
        #expect(await reloaded.pushRegistration(id: again.id) == nil)
    }

    @Test func failedSavesChangeNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let database = try testDatabase(in: temp.url)
        let store = DeviceStore(database: database)
        await store.load()
        let device = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        _ = try await store.registerPush(registration(), id: device.id)
        let revision = await store.revision
        try database.blockWrites(to: .device)
        await #expect(throws: (any Error).self) { try await store.registerPush(registration(kinds: [.stopped]), id: device.id) }
        #expect(await store.pushRegistration(id: device.id)?.kinds == [.waiting])
        await #expect(throws: (any Error).self) { try await store.unregisterPush(id: device.id) }
        #expect(await store.pushRegistration(id: device.id) != nil)
        await #expect(throws: (any Error).self) { try await store.remove(id: device.id) }
        #expect(await store.pushRegistration(id: device.id) != nil)
        #expect(await store.revision == revision)
    }

    @Test func olderRowsLoadWithoutAndUnusableRegistrationsAreDropped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let database = try testDatabase(in: temp.url)
        let base = #"{"id":"ID","name":"n","publicKey":"PK","addedAt":"2026-01-01T00:00:00Z""#
        func row(_ id: String, _ key: String, _ extra: String) -> String {
            base.replacingOccurrences(of: "ID", with: id).replacingOccurrences(of: "PK", with: key) + extra + "}"
        }
        let good = #","pushRegistration":{"relay":"https://push.butitworks.com","id":"r","key":"\#(Self.key)","kinds":["waiting","later"],"muted":false,"registeredAt":"2026-01-01T00:00:00Z"}"#
        try seedRow(database, .device, id: "d-aaaa0001", row("d-aaaa0001", "AAAA", ""))
        try seedRow(database, .device, id: "d-aaaa0002", row("d-aaaa0002", "BBBB", #","pushRegistration":{"relay":"x"}"#))
        try seedRow(database, .device, id: "d-aaaa0003", row("d-aaaa0003", "CCCC", #","pushRegistration":{"relay":"https://r","id":"r","key":"AAAA","kinds":[],"muted":false,"registeredAt":"2026-01-01T00:00:00Z"}"#))
        try seedRow(database, .device, id: "d-aaaa0004", row("d-aaaa0004", "DDDD", good + #","push":{"registered":true,"kinds":["stopped"],"muted":true}"#))
        let store = DeviceStore(database: database)
        await store.load()
        #expect(await store.all().map(\.id) == ["d-aaaa0001", "d-aaaa0002", "d-aaaa0003", "d-aaaa0004"])
        #expect(await store.pushRegistration(id: "d-aaaa0001") == nil)
        #expect(await store.pushRegistration(id: "d-aaaa0002") == nil, "incomplete")
        #expect(await store.pushRegistration(id: "d-aaaa0003") == nil, "a key that isn't 32 bytes")
        #expect(await store.pushRegistration(id: "d-aaaa0004")?.kinds == [.waiting], "an unknown kind dropped")
        // A status written by hand is derived again from the registration, never read back.
        #expect(await store.listing().devices.last?.push == DevicePush(registered: true, kinds: [.waiting], muted: false))
    }

    // MARK: - Requests

    @Test func aPairedDeviceRegistersAndUnregistersWithoutTheKeyEverShowing() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let local = try await f.local()

        #expect(try await peer.request(.pushRegister(params())) == .accepted)
        let stored = try #require(await f.devices.pushRegistration(id: device.id))
        #expect(stored.key == Self.keyBytes)
        #expect(stored.kinds == [.waiting, .finished])
        // Every listing and event carries the status only.
        let pushed = try await nextPush(on: local, device: device.id, where: { $0 != nil })
        #expect(pushed == DevicePush(registered: true, kinds: [.waiting, .finished], muted: false))
        for response in [try await peer.request(.deviceList), try await local.request(.deviceList)] {
            guard case .devices(let list) = response else { Issue.record("expected devices"); continue }
            #expect(list.first { $0.id == device.id }?.push == pushed)
            expectNoSecrets(try json(Envelope.response(id: 1, response)))
        }

        // Idempotent: the same registration again changes nothing visible.
        let seq = f.hub.lastSeq
        #expect(try await peer.request(.pushRegister(params())) == .accepted)
        #expect(f.hub.lastSeq == seq)

        #expect(try await peer.request(.pushUnregister) == .accepted)
        #expect(await f.devices.pushRegistration(id: device.id) == nil)
        #expect(try await nextPush(on: local, device: device.id, where: { $0 == nil }) == nil)
        #expect(try await peer.request(.pushUnregister) == .accepted, "nothing registered: still fine")
        await f.finish()
    }

    @Test func aRelayOutsideTheAllowlistIsRefusedAndNothingStored() async throws {
        let f = try await RemoteFixture(pushRelays: { ["https://relay.example"] })
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        guard case .failure(let error) = try await peer.request(.pushRegister(params())) else {
            Issue.record("expected pushRelayNotAllowed")
            await f.finish()
            return
        }
        #expect(error.code == .pushRelayNotAllowed)
        #expect(error.message.contains("https://push.butitworks.com"))
        #expect(await f.devices.pushRegistration(id: device.id) == nil)
        // The allowed one, in any spelling of the origin, is stored canonical.
        #expect(try await peer.request(.pushRegister(params(relay: "HTTPS://Relay.Example/"))) == .accepted)
        #expect(await f.devices.pushRegistration(id: device.id)?.relay == "https://relay.example")
        await f.finish()
    }

    @Test(arguments: [
        ("http://push.butitworks.com", PushRegistrationTests.relayID, PushRegistrationTests.key),
        ("https://push.butitworks.com/send", PushRegistrationTests.relayID, PushRegistrationTests.key),
        (PushRelay.defaultOrigin, "", PushRegistrationTests.key),
        (PushRelay.defaultOrigin, "bad/id", PushRegistrationTests.key),
        (PushRelay.defaultOrigin, PushRegistrationTests.relayID, Data(count: 16).base64EncodedString()),
        (PushRelay.defaultOrigin, PushRegistrationTests.relayID, "not base64"),
    ])
    func malformedRegistrationsAreInvalidAndStoreNothing(_ relay: String, _ id: String, _ key: String) async throws {
        let f = try await RemoteFixture()
        let deviceKey = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(deviceKey)
        _ = try await f.devices.registerPush(registration(), id: device.id)
        let (peer, _, _) = try await f.remoteClient(key: deviceKey)
        try await peer.hello()
        guard case .failure(let error) = try await peer.request(.pushRegister(params(relay: relay, id: id, key: key, kinds: [.stopped]))) else {
            Issue.record("expected invalidRequest")
            await f.finish()
            return
        }
        #expect(error.code == .invalidRequest)
        #expect(await f.devices.pushRegistration(id: device.id)?.kinds == [.waiting], "the earlier registration stands")
        await f.finish()
    }

    @Test func aLocalConnectionIsRefused() async throws {
        let f = try await RemoteFixture()
        let device = try await f.pair(Curve25519.KeyAgreement.PrivateKey())
        let local = try await f.local()
        for request: Request in [.pushRegister(params()), .pushUnregister] {
            guard case .failure(let error) = try await local.request(request) else {
                Issue.record("\(request.method) passed")
                continue
            }
            #expect(error.code == .invalidRequest)
            #expect(error.message.contains("paired device"))
        }
        #expect(await f.devices.pushRegistration(id: device.id) == nil)
        await f.finish()
    }

    /// #1126: the relay's 404/410 forgets the registration it was sent for, never one the phone made since.
    @Test func forgetPushDropsOnlyTheRegistrationNamingThatRelayID() async throws {
        let f = try await RemoteFixture()
        let device = try await f.pair(Curve25519.KeyAgreement.PrivateKey())
        _ = try await f.devices.registerPush(registration(id: "newer"), id: device.id)
        await f.remote.forgetPush(device: device.id, relayID: Self.relayID)
        #expect(await f.devices.pushRegistration(id: device.id)?.id == "newer")
        #expect(await f.devices.pushRegistrations().keys.sorted() == [device.id])
        await f.remote.forgetPush(device: device.id, relayID: "newer")
        #expect(await f.devices.pushRegistration(id: device.id) == nil)
        #expect(await f.devices.pushRegistrations().isEmpty)
        let reloaded = DeviceStore(database: try testDatabase(in: f.temp.url))
        await reloaded.load()
        #expect(await reloaded.pushRegistration(id: device.id) == nil)
        // Nothing connected in the fixture: no device counts as in the foreground.
        #expect(f.remote.connectedDeviceIDs().isEmpty)
        await f.finish()
    }

    @Test func revokeDropsThePushRegistration() async throws {
        let f = try await RemoteFixture()
        let device = try await f.pair(Curve25519.KeyAgreement.PrivateKey())
        _ = try await f.devices.registerPush(registration(), id: device.id)
        #expect(await f.remote.handle(.deviceRevoke(id: device.id)) == .accepted)
        #expect(await f.devices.pushRegistration(id: device.id) == nil)
        let reloaded = DeviceStore(database: try testDatabase(in: f.temp.url))
        await reloaded.load()
        #expect(await reloaded.pushRegistration(id: device.id) == nil)
        #expect(try storedRows(f.database, .device).isEmpty)
        await f.finish()
    }

    @Test func aFailedSaveAnswersInternalErrorAndStoresNothing() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        try f.database.blockWrites(to: .device)
        guard case .failure(let error) = try await peer.request(.pushRegister(params())) else {
            Issue.record("expected a failure")
            await f.finish()
            return
        }
        #expect(error.code == .internalError)
        expectNoSecrets(error.message)
        #expect(await f.devices.pushRegistration(id: device.id) == nil)
        await f.finish()
    }

    @Test func theServiceAllowsTheSharedRelayByDefault() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = StateStore(paths: PercolatorPaths(root: temp.url), hub: EventHub())
        let remote = RemoteService(hostKey: nil, devices: DeviceStore(database: nil), state: store)
        #expect(remote.pushRelays() == ["https://push.butitworks.com"])
        await remote.shutdown()
    }

    /// The handler's own arm: only a paired remote connection is answered by the server; anything that reaches the
    /// handler has no phone.
    @Test func theHandlerRefusesPushRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        for request: Request in [.pushRegister(params()), .pushUnregister] {
            guard case .failure(let error) = await handler.handle(request) else {
                Issue.record("\(request.method) passed")
                continue
            }
            #expect(error.code == .invalidRequest)
            #expect(error.message == "\(request.method) is only accepted from a paired device")
        }
        await f.terminals.shutdown()
    }

    /// The next `devices` event whose entry for `device` passes `check`, and that entry's `push`.
    /// #1131: a recorded delivery is saved and published with `devices`, never with the key.
    @Test func aRecordedDeliveryIsPublished() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let local = try await f.local()
        #expect(try await peer.request(.pushRegister(params())) == .accepted)
        _ = try await nextPush(on: local, device: device.id, where: { $0 != nil })
        let at = Date(timeIntervalSince1970: 3_000)
        await f.remote.recordPushDelivery(PushDelivery(sentAt: at, result: .timeout), device: device.id, relayID: Self.relayID)
        let pushed = try await nextPush(on: local, device: device.id, where: { $0?.lastResult != nil })
        #expect(pushed?.lastResult == .timeout)
        #expect(pushed?.lastSentAt == at)
        let seq = f.hub.lastSeq
        await f.remote.recordPushDelivery(PushDelivery(sentAt: at, result: .ok), device: "d-00000000", relayID: Self.relayID)
        #expect(f.hub.lastSeq == seq, "an unknown device publishes nothing")
        await f.finish()
    }

    private func nextPush(on peer: Peer, device: String, where check: (DevicePush?) -> Bool) async throws -> DevicePush? {
        while true {
            let event = try await peer.event()
            guard case .devicesUpdated(let list) = event, let entry = list.first(where: { $0.id == device }) else { continue }
            expectNoSecrets(try json(Envelope.event(SequencedEvent(seq: 1, event: event))))
            if check(entry.push) { return entry.push }
        }
    }
}
