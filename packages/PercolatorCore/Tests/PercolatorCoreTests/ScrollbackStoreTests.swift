import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ScrollbackStoreTests {
    private let id = TerminalID(host: HostID(rawValue: "test"))

    private func store(_ temp: TempDir) -> ScrollbackStore {
        ScrollbackStore(directory: temp.url.appending(path: "terminals", directoryHint: .isDirectory))
    }

    @Test func roundTripsOffsetAndBytes() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        let bytes = Data((0 ... 255).map { UInt8($0) })
        try store.write(id, endOffset: 0x0102_0304_0506, data: bytes)
        let read = try #require(store.read(id))
        #expect(read.endOffset == 0x0102_0304_0506)
        #expect(read.data == bytes)
        try store.write(id, endOffset: 7, data: Data())
        #expect(store.read(id)?.endOffset == 7)
        #expect(store.read(id)?.data == Data())
    }

    @Test func layoutIsMagicBigEndianOffsetThenBytes() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        try store.write(id, endOffset: 258, data: Data("hi".utf8))
        let url = try #require(store.url(for: id))
        let file = try Data(contentsOf: url)
        #expect(file == Data("PSB1".utf8) + Data([0, 0, 0, 0, 0, 0, 1, 2]) + Data("hi".utf8))
        #expect(url.lastPathComponent == "\(id.local).scrollback")
    }

    @Test(arguments: [UInt64.max, UInt64.max / 2, UInt64.max / 4 + 1])
    func anAbsurdOffsetReadsAsNilAndIsRemoved(offset: UInt64) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        try store.write(id, endOffset: offset, data: Data("x".utf8))
        let url = try #require(store.url(for: id))
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(store.read(id) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path) == false)
    }

    @Test func theLargestAcceptedOffsetStillAppendsToARing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        try store.write(id, endOffset: ScrollbackStore.maxEndOffset, data: Data("x".utf8))
        let read = try #require(store.read(id))
        var ring = ByteRing(capacity: 16, endOffset: read.endOffset)
        ring.append(Data(count: 1 << 20))
        #expect(ring.endOffset == ScrollbackStore.maxEndOffset + UInt64(1 << 20))
    }

    @Test func aMissingFileReadsAsNil() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(store(temp).read(id) == nil)
    }

    @Test(arguments: [
        Data("PSB1".utf8) + Data([0, 0, 0]),                                     // truncated header
        Data("PSB2".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 0]),                      // wrong magic
        Data(),                                                                  // empty
        Data("PSB1".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 1]) + Data("toolong".utf8), // offset smaller than the bytes
    ])
    func corruptFilesReadAsNilAndAreRemoved(contents: Data) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let url = try #require(store.url(for: id))
        try contents.write(to: url)
        #expect(store.read(id) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path) == false)
    }

    @Test func aFailedWriteLeavesThePreviousFileIntact() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        try store.write(id, endOffset: 5, data: Data("old".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path) }
        #expect(throws: (any Error).self) { try store.write(id, endOffset: 9, data: Data("new".utf8)) }
        let read = try #require(store.read(id))
        #expect(read.endOffset == 5)
        #expect(read.data == Data("old".utf8))
    }

    @Test func removeIsIdempotent() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        store.remove(id)
        try store.write(id, endOffset: 1, data: Data("x".utf8))
        store.remove(id)
        store.remove(id)
        #expect(store.read(id) == nil)
    }

    @Test(arguments: ["../x", "a/b", "..", ".", "", ".hidden", "a\0b", "/etc/passwd", "x y", String(repeating: "a", count: 129)])
    func idsThatAreNotPlainFileNamesNeverTouchTheDisk(local: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = store(temp)
        let bad = TerminalID(host: HostID(rawValue: "test"), local: local)
        #expect(store.url(for: bad) == nil)
        try store.write(bad, endOffset: 1, data: Data("x".utf8))
        #expect(store.read(bad) == nil)
        store.remove(bad)
        // Nothing was created, not even the directory, and nothing outside it was touched.
        #expect(FileManager.default.fileExists(atPath: store.directory.path) == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path).isEmpty)
    }

    @Test func removeCannotEscapeTheDirectory() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let victim = temp.url.appending(path: "x.scrollback")
        try Data("keep".utf8).write(to: victim)
        store(temp).remove(TerminalID(host: HostID(rawValue: "test"), local: "../x"))
        #expect(FileManager.default.fileExists(atPath: victim.path))
    }
}
