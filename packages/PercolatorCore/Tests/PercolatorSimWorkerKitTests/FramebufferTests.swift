import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// Scripted `FrameSource`: returns `frame` or throws `error`, recording each timeout it was asked to honour.
private final class FakeFrameSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var timeouts: [Duration] = []
    let frame: Frame?
    let error: (any Error)?

    init(frame: Frame? = nil, error: (any Error)? = nil) {
        self.frame = frame
        self.error = error
    }

    var requestedTimeouts: [Duration] { lock.lock(); defer { lock.unlock() }; return timeouts }

    func nextFrame(timeout: Duration) async throws -> Frame {
        lock.withLock { timeouts.append(timeout) }
        if let error { throw error }
        return try #require(frame)
    }
}

private final class FakeProvider: FrameSourceProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = []
    let available: Bool
    let source: FakeFrameSource
    let makeError: (any Error)?

    init(available: Bool = true, source: FakeFrameSource, makeError: (any Error)? = nil) {
        self.available = available
        self.source = source
        self.makeError = makeError
    }

    var madeFor: [String] { lock.lock(); defer { lock.unlock() }; return made }

    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { available }

    func makeSource(udid: String, developerDir: String) async throws -> any FrameSource {
        lock.withLock { made.append(udid) }
        if let makeError { throw makeError }
        return source
    }
}

private func table(_ provider: FakeProvider) -> WorkerOpTable {
    WorkerOpTable(developerDir: "/Dev", loader: { nil }).withFramebuffer(provider)
}

private let udid = "7E1A2B3C-0000-4000-8000-000000000001"

@Suite(.timeLimit(.minutes(1))) struct FramePackerTests {
    @Test func stripsRowPaddingToTightBGRA() throws {
        // 4 px wide = 16 bytes of pixels per row, 4 bytes of padding.
        let rows: [[UInt8]] = [Array(0..<16) + [0xEE, 0xEE, 0xEE, 0xEE], Array(16..<32) + [0xEE, 0xEE, 0xEE, 0xEE]]
        let frame = try FramePacker.pack(width: 4, height: 2, bytesPerRow: 20, data: Data(rows.joined()))
        #expect(frame.width == 4)
        #expect(frame.height == 2)
        #expect(frame.bytesPerRow == 16)
        #expect(frame.pixels == Data(0..<32))
    }

    @Test func keepsAlreadyTightRows() throws {
        let data = Data((0..<24).map { UInt8($0) })
        let frame = try FramePacker.pack(width: 3, height: 2, bytesPerRow: 12, data: data)
        #expect(frame.pixels == data)
        #expect(frame.bytesPerRow == 12)
    }

    @Test(arguments: [(0, 2), (2, 0), (-1, 2), (2, -1)])
    func rejectsZeroOrNegativeSize(width: Int, height: Int) {
        #expect(throws: FrameError.zeroSize) {
            try FramePacker.pack(width: width, height: height, bytesPerRow: 64, data: Data(count: 256))
        }
    }

    @Test func rejectsDataShorterThanHeightTimesStride() {
        #expect(throws: FrameError.shortData(expected: 40, actual: 39)) {
            try FramePacker.pack(width: 4, height: 2, bytesPerRow: 20, data: Data(count: 39))
        }
    }

    @Test func rejectsAStrideNarrowerThanARow() {
        #expect(throws: FrameError.badStride) {
            try FramePacker.pack(width: 4, height: 2, bytesPerRow: 15, data: Data(count: 64))
        }
    }

    @Test func reusesTheCallersBuffer() throws {
        var buffer = Data()
        let source = Data((0..<40).map { UInt8($0) })
        _ = try source.withUnsafeBytes { try FramePacker.pack(width: 4, height: 2, bytesPerRow: 20, bytes: $0, into: &buffer) }
        #expect(buffer.count == 32)
        let second = try source.withUnsafeBytes { try FramePacker.pack(width: 2, height: 1, bytesPerRow: 20, bytes: $0, into: &buffer) }
        #expect(buffer.count == 8)
        #expect(second.pixels == Data(0..<8))
    }
}

@Suite(.timeLimit(.minutes(1))) struct FrameOpTests {
    @Test func returnsTheExactBytesAsBase64() async throws {
        let pixels = Data([1, 2, 3, 4, 0xFF, 0xFE, 0xFD, 0xFC])
        let provider = FakeProvider(source: FakeFrameSource(frame: Frame(width: 2, height: 1, bytesPerRow: 8, pixels: pixels)))
        let reply = await table(provider).handle(WorkerRequest(id: 3, op: "frame", udid: udid))
        #expect(reply.ok)
        #expect(reply.id == 3)
        #expect(reply.result == [
            "width": "2", "height": "1", "bytesPerRow": "8", "format": "BGRA", "data": pixels.base64EncodedString(),
        ])
        #expect(provider.source.requestedTimeouts == [.seconds(5)])
        #expect(provider.madeFor == [udid])
    }

    @Test func makesTheSourceOncePerUDID() async {
        let pixels = Data(count: 4)
        let provider = FakeProvider(source: FakeFrameSource(frame: Frame(width: 1, height: 1, bytesPerRow: 4, pixels: pixels)))
        let ops = table(provider)
        _ = await ops.handle(WorkerRequest(id: 1, op: "frame", udid: udid))
        _ = await ops.handle(WorkerRequest(id: 2, op: "frame", udid: udid))
        #expect(provider.madeFor == [udid])
    }

    @Test func honoursATimeoutArgument() async {
        let provider = FakeProvider(source: FakeFrameSource(frame: Frame(width: 1, height: 1, bytesPerRow: 4, pixels: Data(count: 4))))
        _ = await table(provider).handle(WorkerRequest(id: 1, op: "frame", udid: udid, args: ["timeoutMs": "250"]))
        #expect(provider.source.requestedTimeouts == [.milliseconds(250)])
    }

    @Test(arguments: ["0", "-5", "abc", "30001", "1.5"])
    func rejectsABadTimeout(value: String) async {
        let provider = FakeProvider(source: FakeFrameSource(frame: Frame(width: 1, height: 1, bytesPerRow: 4, pixels: Data(count: 4))))
        let reply = await table(provider).handle(WorkerRequest(id: 1, op: "frame", udid: udid, args: ["timeoutMs": value]))
        #expect(reply == .failure(1, "invalid timeoutMs"))
        #expect(provider.source.requestedTimeouts.isEmpty)
    }

    @Test func refusesAFrameTooLargeForOneReplyLine() async {
        let big = Frame(width: 1, height: 1, bytesPerRow: 4, pixels: Data(count: FrameOp.maxRawBytes + 1))
        let reply = await table(FakeProvider(source: FakeFrameSource(frame: big))).handle(WorkerRequest(id: 9, op: "frame", udid: udid))
        #expect(reply == .failure(9, "frame too large"))
    }

    @Test func theLargestAllowedFrameFitsTheLineCapEvenAllSlashes() async throws {
        // 0xFF bytes encode to "////": a JSON encoder escaping "/" would double the line.
        let pixels = Data(repeating: 0xFF, count: FrameOp.maxRawBytes)
        let frame = Frame(width: 1, height: 1, bytesPerRow: 4, pixels: pixels)
        let reply = await table(FakeProvider(source: FakeFrameSource(frame: frame))).handle(WorkerRequest(id: Int.max, op: "frame", udid: udid))
        #expect(reply.ok)
        let line = try WorkerLoop.makeEncoder().encode(reply)
        #expect(line.count + 1 <= WorkerLoop.maxLineBytes)
        #expect(FrameOp.maxRawBytes > 23 << 20)
    }

    @Test func aTimeoutIsAFailure() async {
        let provider = FakeProvider(source: FakeFrameSource(error: FrameError.timedOut))
        let reply = await table(provider).handle(WorkerRequest(id: 4, op: "frame", udid: udid))
        #expect(reply == .failure(4, "frame timed out"))
    }

    @Test func missingCapabilityIsUnavailable() async {
        let provider = FakeProvider(available: false, source: FakeFrameSource(frame: nil))
        let reply = await table(provider).handle(WorkerRequest(id: 5, op: "frame", udid: udid))
        #expect(reply == .failure(5, "framebuffer unavailable"))
        #expect(provider.madeFor.isEmpty)
    }

    @Test func aSourceThatCannotBeMadeIsUnavailableAndRetried() async {
        let provider = FakeProvider(source: FakeFrameSource(frame: nil), makeError: FrameError.unavailable("no display"))
        let ops = table(provider)
        let reply = await ops.handle(WorkerRequest(id: 6, op: "frame", udid: udid))
        #expect(reply == .failure(6, "framebuffer unavailable: no display"))
        _ = await ops.handle(WorkerRequest(id: 7, op: "frame", udid: udid))
        #expect(provider.madeFor == [udid, udid])
    }

    @Test func cancellationIsAFailureNotACrash() async {
        let provider = FakeProvider(source: FakeFrameSource(error: CancellationError()))
        let reply = await table(provider).handle(WorkerRequest(id: 8, op: "frame", udid: udid))
        #expect(reply == .failure(8, "cancelled"))
    }

    @Test(arguments: [true, false])
    func helloAdvertisesFramebufferOnlyWhenTheProbePasses(available: Bool) async {
        let provider = FakeProvider(available: available, source: FakeFrameSource(frame: nil))
        let reply = await table(provider).handle(WorkerRequest(id: 1, op: "hello"))
        let capabilities = reply.result?["capabilities"]?.split(separator: ",").map(String.init) ?? []
        #expect(capabilities.contains("framebuffer") == available)
    }

    @Test func theLiveProbeFailsWithoutCoreSimulator() {
        #expect(!IOSurfaceFrameSourceProvider().isAvailable(nil))
        #expect(!IOSurfaceFrameSourceProvider().isAvailable(LoadedFrameworks(coreSimulator: nil, simulatorKit: nil)))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ReplyChannelTests {
    /// fd 1 stand-in → `channel` pipe; fd 2 stand-in → `sink` pipe. After the redirect the returned fd still reaches
    /// the channel, and anything written to the old descriptor lands in the sink.
    @Test func movesTheReplyChannelOffTheStandardOutputDescriptor() throws {
        let channel = Pipe(), sink = Pipe()
        let stdoutStandIn = dup(channel.fileHandleForWriting.fileDescriptor)
        #expect(stdoutStandIn >= 0)
        let replies = try ReplyChannel.redirect(standardOutput: stdoutStandIn, standardError: sink.fileHandleForWriting.fileDescriptor)
        #expect(replies != stdoutStandIn)
        #expect(fcntl(replies, F_GETFD) & FD_CLOEXEC != 0)

        _ = "reply\n".withCString { write(replies, $0, 6) }
        _ = "noise\n".withCString { write(stdoutStandIn, $0, 6) }
        close(replies)
        close(stdoutStandIn)
        try channel.fileHandleForWriting.close()
        try sink.fileHandleForWriting.close()
        #expect(try channel.fileHandleForReading.readToEnd() == Data("reply\n".utf8))
        #expect(try sink.fileHandleForReading.readToEnd() == Data("noise\n".utf8))
    }

    /// A broken stderr: dup succeeded, dup2 fails → `dup2` error, and the stdout stand-in still reaches its pipe.
    @Test func dup2FailureThrowsAndLeavesStandardOutputUntouched() throws {
        let channel = Pipe()
        let stdoutStandIn = dup(channel.fileHandleForWriting.fileDescriptor)
        // Closed once, below (the read needs EOF). No `defer` as well: the second close hit whatever a parallel test had
        // reopened under that number, failing its pipe with EBADF (#419).
        do {
            _ = try ReplyChannel.redirect(standardOutput: stdoutStandIn, standardError: -1)
            Issue.record("expected dup2 to fail")
        } catch let error as ReplyChannelError {
            #expect(error.call == "dup2")
        }
        _ = "still\n".withCString { write(stdoutStandIn, $0, 6) }
        try channel.fileHandleForWriting.close()
        close(stdoutStandIn)
        #expect(try channel.fileHandleForReading.readToEnd() == Data("still\n".utf8))
    }

    /// fd 1 closed (daemon spawned without stdout): the redirect fails, the failure is logged, replies stay on "fd 1".
    @Test func fallsBackToTheStandardOutputDescriptorWhenItIsClosed() throws {
        // A never-open number: a just-closed fd could be reused by a parallel test.
        let closedFd: Int32 = 30_000
        try #require(fcntl(closedFd, F_GETFD) == -1)
        let logged = LockedBox<[String]>([])
        let handle = ReplyChannel.standardOutputForReplies(standardOutput: closedFd, standardError: 2) { line in
            logged.mutate { $0.append(line) }
        }
        #expect(handle.fileDescriptor == closedFd)
        #expect(logged.value.count == 1)
        #expect(logged.value.first?.contains("could not move replies off stdout") == true)
    }

    @Test func failsOnABadDescriptor() {
        #expect(throws: ReplyChannelError.self) { try ReplyChannel.redirect(standardOutput: -1, standardError: 2) }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
