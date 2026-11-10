import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ScreenshotCacheTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let otherSession = SessionID(host: HostID(rawValue: "h"), local: "other")

    private struct Rig {
        let dir: URL
        let root: URL
        let cache: ScreenshotCache

        init(limits: (entries: Int, bytes: Int) = (ScreenshotCache.maxEntries, ScreenshotCache.maxBytes)) throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "cache-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            root = dir.appending(path: "percolator-sim-full-x")
            cache = ScreenshotCache(root: root, limits: limits)
        }

        func source(_ bytes: Data) throws -> URL {
            let url = dir.appending(path: "src-\(UUID().uuidString).png")
            try bytes.write(to: url)
            return url
        }

        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    private static func bytes(_ count: Int, seed: UInt8 = 1) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
    }

    private func expectCode(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation,
                            _ body: () async throws -> Void) async {
        do { try await body(); Issue.record("did not throw", sourceLocation: sourceLocation) } catch let error as ProtocolError {
            #expect(error.code == code, sourceLocation: sourceLocation)
        } catch { Issue.record("\(error)", sourceLocation: sourceLocation) }
    }

    @Test func adoptMovesTheFileIntoAPrivateDirectory() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let data = Self.bytes(1000)
        let source = try rig.source(data)
        let full = try await rig.cache.adopt(source, size: data.count, session: session, udid: "A1")
        #expect(full.size == 1000)
        #expect(full.path.hasPrefix(rig.root.path + "/"))
        #expect(try Data(contentsOf: URL(filePath: full.path)) == data)
        #expect(FileManager.default.fileExists(atPath: source.path) == false)
        let fileMode = try FileManager.default.attributesOfItem(atPath: full.path)[.posixPermissions] as? Int
        let rootMode = try FileManager.default.attributesOfItem(atPath: rig.root.path)[.posixPermissions] as? Int
        #expect(fileMode == 0o600)
        #expect(rootMode == 0o700)
        #expect(await rig.cache.entryCount == 1)
    }

    @Test func chunksReassembleTheOriginal() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let data = Self.bytes(2500)
        let full = try await rig.cache.adopt(try rig.source(data), size: data.count, session: session, udid: "A1")
        var out = Data()
        var offset = 0
        while offset < data.count {
            let chunk = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: offset, length: 1000)
            #expect(chunk.total == 2500)
            out.append(chunk.data)
            offset += chunk.data.count
        }
        #expect(out == data)
    }

    @Test func readingPastTheEndClampsAndAtTheEndIsEmpty() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let full = try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")
        let tail = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: 8, length: 100)
        #expect(tail.data.count == 2)
        let end = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: 10, length: 5)
        #expect(end.data.isEmpty)
        #expect(end.total == 10)
    }

    @Test func captureCapEqualsTheWireMaxSize() {
        #expect(SimulatorService.maxCaptureBytes == SimulatorFullCapture.maxSize)
    }

    @Test func hostileRangesAreInvalid() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let full = try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")
        let cases: [(Int, Int)] = [(0, 0), (0, -1), (0, SimulatorFullCapture.maxChunkBytes + 1), (-1, 5), (Int.min, 5),
                                   (11, 5), (Int.max, 5), (0, Int.max), (0, Int.min)]
        for (offset, length) in cases {
            await expectCode(.invalidRequest) {
                _ = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: offset, length: length)
            }
        }
        // The largest allowed chunk is fine.
        let chunk = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: 0,
                                             length: SimulatorFullCapture.maxChunkBytes)
        #expect(chunk.data.count == 10)
    }

    @Test func unknownIdWrongSessionAndWrongDeviceAreNotFound() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let full = try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")
        await expectCode(.notFound) { _ = try await rig.cache.read(id: "nope", session: session, udid: "A1", offset: 0, length: 5) }
        await expectCode(.notFound) { _ = try await rig.cache.read(id: full.id, session: otherSession, udid: "A1", offset: 0, length: 5) }
        await expectCode(.notFound) { _ = try await rig.cache.read(id: full.id, session: session, udid: "B2", offset: 0, length: 5) }
    }

    @Test func aFifthEntryEvictsTheOldest() async throws {
        let rig = try Rig(); defer { rig.remove() }
        var captures: [SimulatorFullCapture] = []
        for i in 0..<5 {
            captures.append(try await rig.cache.adopt(try rig.source(Self.bytes(10, seed: UInt8(i))), size: 10, session: session, udid: "A1"))
        }
        #expect(await rig.cache.entryCount == 4)
        #expect(FileManager.default.fileExists(atPath: captures[0].path) == false)
        #expect(FileManager.default.fileExists(atPath: captures[1].path))
        await expectCode(.notFound) { _ = try await rig.cache.read(id: captures[0].id, session: session, udid: "A1", offset: 0, length: 5) }
        _ = try await rig.cache.read(id: captures[4].id, session: session, udid: "A1", offset: 0, length: 5)
    }

    @Test func theByteBudgetEvictsOldestUntilUnderIt() async throws {
        let rig = try Rig(limits: (entries: 10, bytes: 25)); defer { rig.remove() }
        var captures: [SimulatorFullCapture] = []
        for _ in 0..<3 { captures.append(try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")) }
        #expect(await rig.cache.entryCount == 2)
        #expect(FileManager.default.fileExists(atPath: captures[0].path) == false)
        #expect(FileManager.default.fileExists(atPath: captures[2].path))
    }

    @Test func aSingleEntryOverTheBudgetIsKeptAlone() async throws {
        let rig = try Rig(limits: (entries: 10, bytes: 5)); defer { rig.remove() }
        let first = try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")
        #expect(await rig.cache.entryCount == 1)
        let second = try await rig.cache.adopt(try rig.source(Self.bytes(20)), size: 20, session: session, udid: "A1")
        #expect(await rig.cache.entryCount == 1)
        #expect(FileManager.default.fileExists(atPath: first.path) == false)
        #expect(try await rig.cache.read(id: second.id, session: session, udid: "A1", offset: 0, length: 20).total == 20)
    }

    @Test func removeAllDeletesTheDirectory() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let full = try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")
        await rig.cache.removeAll()
        #expect(FileManager.default.fileExists(atPath: rig.root.path) == false)
        #expect(await rig.cache.entryCount == 0)
        await expectCode(.notFound) { _ = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: 0, length: 5) }
    }

    @Test func adoptAfterRemoveAllThrowsAndLeaksNothing() async throws {
        let rig = try Rig(); defer { rig.remove() }
        await rig.cache.removeAll()
        let source = try rig.source(Self.bytes(10))
        await #expect(throws: ProtocolError.self) {
            _ = try await rig.cache.adopt(source, size: 10, session: session, udid: "A1")
        }
        #expect(FileManager.default.fileExists(atPath: rig.root.path) == false)
        #expect(await rig.cache.entryCount == 0)
    }

    @Test func aVanishedFileDropsTheEntry() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let full = try await rig.cache.adopt(try rig.source(Self.bytes(10)), size: 10, session: session, udid: "A1")
        try FileManager.default.removeItem(atPath: full.path)
        await expectCode(.notFound) { _ = try await rig.cache.read(id: full.id, session: session, udid: "A1", offset: 0, length: 5) }
        #expect(await rig.cache.entryCount == 0)
    }

    @Test func aFailedMoveThrowsAndKeepsNothing() async throws {
        let rig = try Rig(); defer { rig.remove() }
        await #expect(throws: (any Error).self) {
            _ = try await rig.cache.adopt(rig.dir.appending(path: "missing.png"), size: 10, session: session, udid: "A1")
        }
        #expect(await rig.cache.entryCount == 0)
    }

    @Test func initSweepsOnlyStaleSiblingDirectories() async throws {
        let rig = try Rig(); defer { rig.remove() }
        let old = rig.dir.appending(path: "percolator-sim-full-old")
        let young = rig.dir.appending(path: "percolator-sim-full-young")
        let other = rig.dir.appending(path: "unrelated-old")
        for url in [old, young, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let past = Date().addingTimeInterval(-25 * 3600)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: other.path)
        ScreenshotCache.sweepStale(in: rig.dir, besides: rig.root)
        #expect(FileManager.default.fileExists(atPath: old.path) == false)
        #expect(FileManager.default.fileExists(atPath: young.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
