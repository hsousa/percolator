import Foundation
import PercolatorProtocol
import Testing
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DeviceStoreTests {
    private let temp: TempDir
    private let database: DaemonDatabase

    init() throws {
        temp = try TempDir()
        database = try testDatabase(in: temp.url)
    }

    private func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }
    private func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func row(_ id: String, key: String = "AAAA") -> String {
        #"{"id":"\#(id)","name":"n","publicKey":"\#(key)","addedAt":"2026-01-01T00:00:00Z"}"#
    }

    private func loaded(_ database: DaemonDatabase?) async -> DeviceStore {
        let store = DeviceStore(database: database)
        await store.load()
        return store
    }

    /// A loaded store on a database opened anew, as a restarted daemon's.
    private func restarted() async throws -> DeviceStore {
        let reopened = try testDatabase(in: temp.url)
        return await loaded(reopened)
    }

    @Test func addFindRemoveRoundTripsAcrossInstances() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        let device = try await store.add(name: "iPhone", key: key(1))
        #expect(device.id.hasPrefix("d-") && device.id.count == 10)
        #expect(PercolatorPaths.isSafeFileName(device.id))
        #expect(try storedRows(database, .device).keys.sorted() == [device.id])

        let again = try await restarted()
        #expect(await again.all() == [device])
        #expect(await again.device(forKey: key(1)) == device)
        #expect(await again.device(forKey: key(2)) == nil)
        #expect(try await again.remove(id: device.id) == device)
        #expect(try await again.remove(id: device.id) == nil)

        #expect(try await restarted().all().isEmpty)
        #expect(try storedRows(database, .device).isEmpty)
    }

    @Test func olderRowWithoutLastSeenLoads() async throws {
        defer { temp.remove() }
        try seedRow(database, .device, id: "d-aaaa0001", row("d-aaaa0001"))
        let all = await loaded(database).all()
        try #require(all.count == 1)
        #expect(all[0].lastSeen == nil)
        #expect(all[0].kind == nil)
    }

    /// #433: `setKind` saves and bumps the revision only when the kind changes; an unknown id changes nothing.
    @Test func setKindPersistsAndBumpsOnlyOnChange() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        let device = try await store.add(name: "iPhone", key: key(1))
        let before = await store.revision
        #expect(await store.setKind(.ios, id: device.id))
        #expect(await store.revision == before + 1)
        #expect(await !store.setKind(.ios, id: device.id))
        #expect(await store.revision == before + 1)
        #expect(await !store.setKind(.ios, id: "d-ffffffff"))
        #expect(try await restarted().all().first?.kind == .ios)
    }

    @Test func aRowWithAnUnknownKindLoadsTheDeviceWithoutIt() async throws {
        defer { temp.remove() }
        let json = #"{"id":"d-aaaa0001","name":"n","publicKey":"AAAA","addedAt":"2026-01-01T00:00:00Z","kind":"watch"}"#
        try seedRow(database, .device, id: "d-aaaa0001", json)
        #expect(await loaded(database).all().map(\.kind) == [nil])
    }

    /// A row whose json doesn't decode, or names another id than the row's, is dropped alone; loading writes nothing.
    @Test func unusableRowsAreDroppedAndTheOthersLoad() async throws {
        defer { temp.remove() }
        try seedRow(database, .device, id: "d-bad00001", "not json {")
        try seedRow(database, .device, id: "d-bad00002", #"{"id":"d-bad00002"}"#)
        try seedRow(database, .device, id: "d-bad00003", row("d-other001", key: "BBBB"))
        try seedRow(database, .device, id: "d-ok000001", row("d-ok000001", key: "BBBB"))
        try seedRow(database, .device, id: "d-ok000002", row("d-ok000002", key: "CCCC"))
        let before = try storedRows(database, .device)
        #expect(await loaded(database).all().map(\.id) == ["d-ok000001", "d-ok000002"])
        #expect(try storedRows(database, .device) == before)
    }

    /// All share one public key: a dropped row never claims it.
    @Test func unsafeIDsAreFilteredOnLoad() async throws {
        defer { temp.remove() }
        for id in ["../evil", "a/b", ".hidden", "", "d-ok000001"] {
            try seedRow(database, .device, id: id, row(id))
        }
        #expect(await loaded(database).all().map(\.id) == ["d-ok000001"])
    }

    /// First written wins, whatever the ids sort like.
    @Test func duplicatePublicKeysAreFilteredOnLoadKeepingTheFirst() async throws {
        defer { temp.remove() }
        for (id, key) in [("d-aaaa0002", "AAAA"), ("d-aaaa0001", "AAAA"), ("d-aaaa0003", "BBBB")] {
            try seedRow(database, .device, id: id, row(id, key: key))
        }
        #expect(await loaded(database).all().map(\.id) == ["d-aaaa0002", "d-aaaa0003"])
    }

    @Test func duplicateKeyAndBadKeyAreRejected() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        _ = try await store.add(name: "a", key: key(1))
        await #expect(throws: ProtocolError.self) { try await store.add(name: "b", key: key(1)) }
        await #expect(throws: ProtocolError.self) { try await store.add(name: "c", key: Data(count: 5)) }
        #expect(await store.all().count == 1)
    }

    @Test func withoutADatabaseNothingLoadsAndAddThrows() async throws {
        defer { temp.remove() }
        let store = await loaded(nil)
        #expect(await store.all().isEmpty)
        await #expect(throws: ProtocolError.self) { try await store.add(name: "a", key: key(1)) }
        #expect(await store.all().isEmpty)
    }

    @Test func unreadableDevicesLoadEmptyAndAddThrows() async throws {
        defer { temp.remove() }
        try database.dropTable(.device)
        let store = await loaded(database)
        #expect(await store.all().isEmpty)
        await #expect(throws: ProtocolError.self) { try await store.add(name: "a", key: key(1)) }
        #expect(await store.all().isEmpty)
    }

    @Test func privateFileIsCreated0600AndCleansUpOnFailure() throws {
        defer { temp.remove() }
        let directory = temp.url.appending(path: "private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "f.json")
        try PrivateFile.write(Data("one".utf8), to: file)
        #expect(try mode(file) == 0o600)
        #expect(try Data(contentsOf: file) == Data("one".utf8))
        try PrivateFile.write(Data("two".utf8), to: file)
        #expect(try Data(contentsOf: file) == Data("two".utf8))
        // A directory in the way: the rename fails and the temp file goes.
        let blocked = directory.appending(path: "dir")
        try FileManager.default.createDirectory(at: blocked.appending(path: "child"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try PrivateFile.write(Data("x".utf8), to: blocked) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["dir", "f.json"])
    }

    @Test func failedSaveRollsBackAddAndRemove() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        let kept = try await store.add(name: "kept", key: key(1))
        let revision = await store.revision
        let rows = try storedRows(database, .device)
        try database.blockWrites(to: .device)
        await #expect(throws: (any Error).self) { try await store.add(name: "lost", key: key(2)) }
        #expect(await store.all() == [kept])
        await #expect(throws: (any Error).self) { try await store.remove(id: kept.id) }
        #expect(await store.all() == [kept])
        #expect(await store.revision == revision)
        #expect(try storedRows(database, .device) == rows)
    }

    /// Like `touch`: a failed save keeps the new kind in memory (logged), no rollback.
    @Test func aFailedKindSaveKeepsTheKindInMemory() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        let device = try await store.add(name: "iPhone", key: key(1))
        try database.blockWrites(to: .device)
        #expect(await store.setKind(.ios, id: device.id))
        #expect(await store.all().first?.kind == .ios)
    }

    @Test func aFailedTouchSaveKeepsTheLastSeenInMemory() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        let device = try await store.add(name: "iPhone", key: key(1))
        try database.blockWrites(to: .device)
        await store.touch(id: device.id, at: Date(timeIntervalSince1970: 5_000))
        #expect(await store.all().first?.lastSeen == Date(timeIntervalSince1970: 5_000))
    }

    @Test func touchSavesAtMostOncePerMinutePerDevice() async throws {
        defer { temp.remove() }
        let store = await loaded(database)
        let device = try await store.add(name: "a", key: key(1))
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func stored() async throws -> Date? { try await restarted().all().first?.lastSeen }
        await store.touch(id: device.id, at: t0)
        #expect(try await stored() == t0)
        await store.touch(id: device.id, at: t0.addingTimeInterval(30))
        #expect(try await stored() == t0)
        #expect(await store.all()[0].lastSeen == t0.addingTimeInterval(30))
        await store.touch(id: device.id, at: t0.addingTimeInterval(61))
        #expect(try await stored() == t0.addingTimeInterval(61))
        await store.touch(id: "d-unknown1", at: t0)
    }
}
