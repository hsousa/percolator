import Darwin
import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct LocalFullScreenshotReaderTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func read(_ url: URL, _ size: Int) async throws -> Data {
        try await LocalFullScreenshotReader.read(url, expectedSize: size)
    }

    @Test func aRegularFileOfTheExpectedSizeIsReturned() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data((0..<5000).map { UInt8($0 % 251) })
        let file = dir.appending(path: "a.png")
        try bytes.write(to: file)
        #expect(try await read(file, bytes.count) == bytes)
    }

    @Test func aSizeMismatchOrAFileBiggerThanExpectedThrows() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.png")
        try Data(count: 100).write(to: file)
        await #expect(throws: (any Error).self) { try await read(file, 101) }
        await #expect(throws: (any Error).self) { try await read(file, 99) }
        await #expect(throws: (any Error).self) { try await read(file, 10) }
    }

    @Test func expectedSizeOutsideTheBoundsThrows() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.png")
        try Data(count: 10).write(to: file)
        await #expect(throws: (any Error).self) { try await read(file, 0) }
        await #expect(throws: (any Error).self) { try await read(file, -1) }
        await #expect(throws: (any Error).self) { try await read(file, SimulatorFullCapture.maxSize + 1) }
    }

    @Test func aDirectoryOrASymlinkThrows() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.png")
        try Data(count: 10).write(to: file)
        let link = dir.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        await #expect(throws: (any Error).self) { try await read(link, 10) }
        await #expect(throws: (any Error).self) { try await read(dir, 10) }
    }

    @Test(.timeLimit(.minutes(1))) func aFifoThrowsWithoutBlocking() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appending(path: "fifo.png")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        await #expect(throws: (any Error).self) { try await read(fifo, 10) }
    }

    @Test func aFailingPathDoesNotLeakDescriptors() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.png")
        try Data(count: 10).write(to: file)
        for _ in 0..<400 { _ = try? await read(file, 11) }
        #expect(try await read(file, 10) == Data(count: 10))
    }
}
