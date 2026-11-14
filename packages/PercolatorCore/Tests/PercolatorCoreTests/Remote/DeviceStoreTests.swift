import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DeviceStoreTests {
    private func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }
    private func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func addFindRemoveRoundTripsAcrossInstances() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "remote/devices.json")
        let store = DeviceStore(file: file)
        await store.load()
        let device = try await store.add(name: "iPhone", key: key(1))
        #expect(device.id.hasPrefix("d-") && device.id.count == 10)
        #expect(PercolatorPaths.isSafeFileName(device.id))
        #expect(try mode(file) == 0o600)
        #expect(try mode(file.deletingLastPathComponent()) == 0o700)

        let again = DeviceStore(file: file)
        await again.load()
        #expect(await again.all() == [device])
        #expect(await again.device(forKey: key(1)) == device)
        #expect(await again.device(forKey: key(2)) == nil)
        #expect(try await again.remove(id: device.id) == device)
        #expect(try await again.remove(id: device.id) == nil)

        let third = DeviceStore(file: file)
        await third.load()
        #expect(await third.all().isEmpty)
    }

    @Test func olderFileWithoutLastSeenLoads() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        try Data(#"{"version":1,"devices":[{"id":"d-aaaa0001","name":"n","publicKey":"AAAA","addedAt":"2026-01-01T00:00:00Z"}]}"#.utf8).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        let all = await store.all()
        try #require(all.count == 1)
        #expect(all[0].lastSeen == nil)
        #expect(all[0].kind == nil)
    }

    /// #433: `setKind` saves and bumps the revision only when the kind changes; an unknown id changes nothing.
    @Test func setKindPersistsAndBumpsOnlyOnChange() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let store = DeviceStore(file: file)
        await store.load()
        let device = try await store.add(name: "iPhone", key: key(1))
        let before = await store.revision
        #expect(await store.setKind(.ios, id: device.id))
        #expect(await store.revision == before + 1)
        #expect(await !store.setKind(.ios, id: device.id))
        #expect(await store.revision == before + 1)
        #expect(await !store.setKind(.ios, id: "d-ffffffff"))
        let again = DeviceStore(file: file)
        await again.load()
        #expect(await again.all().first?.kind == .ios)
    }

    @Test func aFileWithAnUnknownKindLoadsTheDeviceWithoutIt() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let text = #"{"version":1,"devices":[{"id":"d-aaaa0001","name":"n","publicKey":"AAAA","addedAt":"2026-01-01T00:00:00Z","kind":"watch"}]}"#
        try Data(text.utf8).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        #expect(await store.all().map(\.kind) == [nil])
    }

    @Test func newerVersionLoadsEmptyAndIsLeftUntouched() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let text = #"{"version":99,"devices":[{"id":"d-aaaa0001","name":"n","publicKey":"AAAA","addedAt":"2026-01-01T00:00:00Z"}]}"#
        try Data(text.utf8).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        #expect(await store.all().isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
        _ = try await store.add(name: "x", key: key(3))
        #expect(try String(contentsOf: file, encoding: .utf8) != text)
    }

    @Test func corruptFileLoadsEmptyAndIsLeftUntouched() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        try Data("not json {".utf8).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        #expect(await store.all().isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "not json {")
    }

    @Test func unsafeAndDuplicateIDsAreFilteredOnLoad() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        func entry(_ id: String) -> String { #"{"id":"\#(id)","name":"n","publicKey":"AAAA","addedAt":"2026-01-01T00:00:00Z"}"# }
        let ids = ["../evil", "a/b", ".hidden", "", "d-ok000001", "d-ok000001"]
        try Data(#"{"version":1,"devices":[\#(ids.map(entry).joined(separator: ","))]}"#.utf8).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        #expect(await store.all().map(\.id) == ["d-ok000001"])
    }

    @Test func duplicatePublicKeysAreFilteredOnLoadKeepingTheFirst() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        func entry(_ id: String, _ key: String) -> String { #"{"id":"\#(id)","name":"n","publicKey":"\#(key)","addedAt":"2026-01-01T00:00:00Z"}"# }
        let entries = [entry("d-aaaa0001", "AAAA"), entry("d-aaaa0002", "AAAA"), entry("d-aaaa0003", "BBBB")]
        try Data(#"{"version":1,"devices":[\#(entries.joined(separator: ","))]}"#.utf8).write(to: file)
        let store = DeviceStore(file: file)
        await store.load()
        #expect(await store.all().map(\.id) == ["d-aaaa0001", "d-aaaa0003"])
    }

    @Test func duplicateKeyAndBadKeyAreRejected() async throws {
        let temp = try TempDir()
        let store = DeviceStore(file: temp.url.appending(path: "devices.json"))
        await store.load()
        _ = try await store.add(name: "a", key: key(1))
        await #expect(throws: ProtocolError.self) { try await store.add(name: "b", key: key(1)) }
        await #expect(throws: ProtocolError.self) { try await store.add(name: "c", key: Data(count: 5)) }
        #expect(await store.all().count == 1)
    }

    /// The file is replaced by a new one created 0600 (never chmod-ed after the bytes land), and no temp is left.
    @Test func saveReplacesALooseFileWithAPrivateOne() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        try Data(#"{"version": 1, "devices": []}"#.utf8).write(to: file)
        chmod(file.path, 0o644)
        let before = (try FileManager.default.attributesOfItem(atPath: file.path))[.systemFileNumber] as? NSNumber
        let store = DeviceStore(file: file)
        await store.load()
        _ = try await store.add(name: "a", key: key(1))
        #expect(try mode(file) == 0o600)
        let after = (try FileManager.default.attributesOfItem(atPath: file.path))[.systemFileNumber] as? NSNumber
        #expect(before != after)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path) == ["devices.json"])
    }

    @Test func privateFileIsCreated0600AndCleansUpOnFailure() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "f.json")
        try PrivateFile.write(Data("one".utf8), to: file)
        #expect(try mode(file) == 0o600)
        #expect(try Data(contentsOf: file) == Data("one".utf8))
        try PrivateFile.write(Data("two".utf8), to: file)
        #expect(try Data(contentsOf: file) == Data("two".utf8))
        // A directory in the way: the rename fails and the temp file goes.
        let blocked = temp.url.appending(path: "dir")
        try FileManager.default.createDirectory(at: blocked.appending(path: "child"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try PrivateFile.write(Data("x".utf8), to: blocked) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path).sorted() == ["dir", "f.json"])
    }

    @Test func failedSaveRollsBackAddAndRemove() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let store = DeviceStore(file: file)
        await store.load()
        let kept = try await store.add(name: "kept", key: key(1))
        let revision = await store.revision
        // A directory where the file goes makes the atomic replace fail.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) { try await store.add(name: "lost", key: key(2)) }
        #expect(await store.all() == [kept])
        await #expect(throws: (any Error).self) { try await store.remove(id: kept.id) }
        #expect(await store.all() == [kept])
        #expect(await store.revision == revision)
    }

    /// Like `touch`: a failed save keeps the new kind in memory (logged), no rollback.
    @Test func aFailedKindSaveKeepsTheKindInMemory() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let store = DeviceStore(file: file)
        await store.load()
        let device = try await store.add(name: "iPhone", key: key(1))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        #expect(await store.setKind(.ios, id: device.id))
        #expect(await store.all().first?.kind == .ios)
    }

    @Test func touchSavesAtMostOncePerMinutePerDevice() async throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "devices.json")
        let store = DeviceStore(file: file)
        await store.load()
        let device = try await store.add(name: "a", key: key(1))
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func onDisk() async throws -> Date? {
            let fresh = DeviceStore(file: file)
            await fresh.load()
            return await fresh.all().first?.lastSeen
        }
        await store.touch(id: device.id, at: t0)
        #expect(try await onDisk() == t0)
        await store.touch(id: device.id, at: t0.addingTimeInterval(30))
        #expect(try await onDisk() == t0)
        #expect(await store.all()[0].lastSeen == t0.addingTimeInterval(30))
        await store.touch(id: device.id, at: t0.addingTimeInterval(61))
        #expect(try await onDisk() == t0.addingTimeInterval(61))
        await store.touch(id: "d-unknown1", at: t0)
    }
}
