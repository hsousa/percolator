import Foundation
import PercolatorProtocol
import Testing
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

/// A device's last push delivery (#1131): in memory and on its row, shown in `Device.push`, never with the key.
@Suite(.timeLimit(.minutes(1))) struct PushDeliveryStoreTests {
    private static let keyBytes = Data((0..<32).map { UInt8($0) })
    private static let relayID = "relayDevice0123456789abcdef"
    private static let at = Date(timeIntervalSince1970: 2_000)

    private func registration(kinds: [NotificationKind] = [.waiting]) -> PushRegistration {
        PushRegistration(relay: PushRelay.defaultOrigin, id: Self.relayID, key: Self.keyBytes, kinds: kinds, muted: false, registeredAt: .distantPast)
    }

    private func store(_ temp: TempDir) async throws -> (DeviceStore, Device) {
        let (store, device, _) = try await storeAndDatabase(temp)
        return (store, device)
    }

    private func storeAndDatabase(_ temp: TempDir) async throws -> (DeviceStore, Device, DaemonDatabase) {
        let database = try testDatabase(in: temp.url)
        let store = DeviceStore(database: database)
        await store.load()
        let device = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        _ = try await store.registerPush(registration(), id: device.id)
        return (store, device, database)
    }

    @Test func aDeliveryShowsInTheListingAndSurvivesARestart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, device, database) = try await storeAndDatabase(temp)
        let revision = await store.revision
        #expect(await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .relayError, error: "HTTP 500"), id: device.id, relayID: Self.relayID))
        #expect(await store.revision == revision + 1)
        let expected = DevicePush(
            registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.at, lastResult: .relayError, lastError: "HTTP 500")
        #expect(await store.listing().devices.first?.push == expected)
        #expect(await store.listing(connected: { [] }).devices.first?.push == expected)
        #expect(await store.all().first?.push == nil)

        let row = try #require(try storedRows(database, .device)[device.id])
        #expect(row.contains("pushDelivery"))
        let reloaded = DeviceStore(database: try testDatabase(in: temp.url))
        await reloaded.load()
        #expect(await reloaded.listing().devices.first?.push == expected)
        // The key and relay id never reach a listing.
        let listed = String(decoding: try PercolatorJSON.encoder().encode(await reloaded.listing().devices), as: UTF8.self)
        #expect(!listed.contains(Self.keyBytes.base64EncodedString()))
        #expect(!listed.contains(Self.relayID))
    }

    @Test func aNewerDeliveryReplacesTheLast() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, device) = try await store(temp)
        _ = await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .timeout, error: nil), id: device.id, relayID: Self.relayID)
        _ = await store.recordPushDelivery(PushDelivery(sentAt: Self.at + 60, result: .ok, error: nil), id: device.id, relayID: Self.relayID)
        let push = try #require(await store.listing().devices.first?.push)
        #expect(push.lastResult == .ok)
        #expect(push.lastSentAt == Self.at + 60)
        #expect(push.lastError == nil)
    }

    @Test func aGoneDeviceKeepsItsLastDeliveryUnregistered() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, device) = try await store(temp)
        _ = await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .gone, error: nil), id: device.id, relayID: Self.relayID)
        #expect(try await store.forgetPush(id: device.id, relayID: Self.relayID))
        let gone = DevicePush(registered: false, kinds: [], muted: false, lastSentAt: Self.at, lastResult: .gone)
        #expect(await store.listing().devices.first?.push == gone)
        let reloaded = DeviceStore(database: try testDatabase(in: temp.url))
        await reloaded.load()
        #expect(await reloaded.listing().devices.first?.push == gone)
        // Registering again shows registered, with the last delivery until the next one.
        _ = try await reloaded.registerPush(registration(), id: device.id)
        #expect(await reloaded.listing().devices.first?.push?.registered == true)
        #expect(await reloaded.listing().devices.first?.push?.lastResult == .gone)
    }

    @Test func unregisterAndRevokeDropTheDelivery() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, device) = try await store(temp)
        _ = await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .ok, error: nil), id: device.id, relayID: Self.relayID)
        #expect(try await store.unregisterPush(id: device.id))
        #expect(await store.listing().devices.first?.push == nil)
        _ = try await store.registerPush(registration(), id: device.id)
        _ = await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .ok, error: nil), id: device.id, relayID: Self.relayID)
        _ = try await store.remove(id: device.id)
        let again = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        #expect(await store.listing().devices.first { $0.id == again.id }?.push == nil)
        let reloaded = DeviceStore(database: try testDatabase(in: temp.url))
        await reloaded.load()
        #expect(await reloaded.listing().devices.map(\.push) == [nil])
    }

    /// A push to a registration the phone has since replaced says nothing about the new one.
    @Test func aDeliveryForAnOlderRegistrationIsIgnored() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, device) = try await store(temp)
        let revision = await store.revision
        #expect(await !store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .gone), id: device.id, relayID: "older"))
        #expect(await store.revision == revision)
        #expect(await store.listing().devices.first?.push?.lastResult == nil)
    }

    /// The relay said gone, then the phone turned push off: nothing is left to show.
    @Test func unregisteringAfterAGoneDropsTheDelivery() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, device) = try await store(temp)
        _ = await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .gone), id: device.id, relayID: Self.relayID)
        _ = try await store.forgetPush(id: device.id, relayID: Self.relayID)
        let revision = await store.revision
        #expect(try await store.unregisterPush(id: device.id))
        #expect(await store.revision == revision + 1)
        #expect(await store.listing().devices.first?.push == nil)
        #expect(try await !store.unregisterPush(id: device.id), "nothing left")
        let reloaded = DeviceStore(database: try testDatabase(in: temp.url))
        await reloaded.load()
        #expect(await reloaded.listing().devices.first?.push == nil)
    }

    @Test func aDeliveryForAnUnknownDeviceIsIgnored() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (store, _) = try await store(temp)
        let revision = await store.revision
        #expect(await !store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .ok, error: nil), id: "d-00000000", relayID: Self.relayID))
        #expect(await store.revision == revision)
    }

    @Test func aDeliveryThatCantBeSavedStaysInMemory() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let database = try testDatabase(in: temp.url)
        let store = DeviceStore(database: database)
        await store.load()
        let device = try await store.add(name: "Phone", key: Data(repeating: 1, count: 32))
        _ = try await store.registerPush(registration(), id: device.id)
        try database.blockWrites(to: .device)
        #expect(await store.recordPushDelivery(PushDelivery(sentAt: Self.at, result: .ok, error: nil), id: device.id, relayID: Self.relayID))
        #expect(await store.listing().devices.first?.push?.lastResult == .ok)
    }

    @Test func malformedStoredDeliveriesAreDropped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let database = try testDatabase(in: temp.url)
        let base = #"{"id":"d-aaaa0001","name":"n","publicKey":"AAAA","addedAt":"2026-01-01T00:00:00Z","pushDelivery":"#
        try seedRow(database, .device, id: "d-aaaa0001", base + #"{"sentAt":"x","result":"ok"}}"#)
        try seedRow(
            database, .device, id: "d-aaaa0002",
            #"{"id":"d-aaaa0002","name":"n","publicKey":"BBBB","addedAt":"2026-01-01T00:00:00Z","pushDelivery":{"sentAt":"2026-01-01T00:00:00Z","result":"later"}}"#)
        let store = DeviceStore(database: database)
        await store.load()
        #expect(await store.all().count == 2, "the devices stay")
        #expect(await store.listing().devices.map(\.push) == [nil, nil])
    }
}
