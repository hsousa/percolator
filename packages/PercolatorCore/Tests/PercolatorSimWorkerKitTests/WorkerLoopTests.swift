import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// Echoes the op back, with a configurable delay per op so ordering can be probed.
private struct EchoOps: WorkerOps {
    func handle(_ request: WorkerRequest) async -> WorkerReply {
        if request.op == "slow" { try? await Task.sleep(for: .milliseconds(150)) }
        return .success(request.id, ["op": request.op, "udid": request.udid])
    }
}

/// Never answers `hang` and ignores cancellation, like a stuck CoreSimulator call.
private struct HangingOps: WorkerOps {
    func handle(_ request: WorkerRequest) async -> WorkerReply {
        if request.op == "hang" { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        return .success(request.id)
    }
}

private struct LoopResult {
    let lines: [[String: Any]]
    let logs: [String]
}

private final class Logs: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ message: String) { lock.lock(); items.append(message); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Feeds `input` to the loop, closes stdin, returns every stdout line.
private func runLoop(
    _ input: Data, ops: some WorkerOps = EchoOps(), maxLineBytes: Int = WorkerLoop.maxLineBytes,
    // Not the grace under test: work outstanding at EOF finishes on a loaded machine too (#1234).
    eofGrace: Duration = TestTiming.beyondTheTimeLimit
) async throws -> LoopResult {
    let stdin = Pipe(), stdout = Pipe()
    let logs = Logs()
    let writer = Task.detached {
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
    }
    await WorkerLoop.run(
        input: stdin.fileHandleForReading, output: stdout.fileHandleForWriting, ops: ops,
        maxLineBytes: maxLineBytes, eofGrace: eofGrace, log: { logs.add($0) }
    )
    await writer.value
    try stdout.fileHandleForWriting.close()
    let data = try stdout.fileHandleForReading.readToEnd() ?? Data()
    let lines = try data.split(separator: 0x0A).map { try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
    return LoopResult(lines: lines, logs: logs.all)
}

@Suite(.timeLimit(.minutes(1))) struct WorkerLoopTests {
    @Test(.timeLimit(.minutes(1)))
    func echoesARequestAsOneReplyLine() async throws {
        let out = try await runLoop(Data(#"{"id":7,"op":"hello","udid":"u","args":{}}"#.utf8 + [0x0A]))
        #expect(out.lines.count == 1)
        #expect(out.lines.first?["id"] as? Int == 7)
        #expect(out.lines.first?["ok"] as? Bool == true)
        #expect((out.lines.first?["result"] as? [String: String])?["op"] == "hello")
    }

    @Test(.timeLimit(.minutes(1)))
    func endOfInputEndsTheLoopWithoutAReply() async throws {
        let out = try await runLoop(Data())
        #expect(out.lines.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnterminatedLastLineIsStillAnswered() async throws {
        let out = try await runLoop(Data(#"{"id":1,"op":"a"}"#.utf8))
        #expect(out.lines.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMalformedLineGetsAnId0FailureAndTheLoopContinues() async throws {
        let input = "not json\n{\"id\":2,\"op\":\"a\"}\n"
        let out = try await runLoop(Data(input.utf8))
        #expect(out.lines.count == 2)
        #expect(out.lines.first?["id"] as? Int == 0)
        #expect(out.lines.first?["ok"] as? Bool == false)
        #expect(out.lines.last?["id"] as? Int == 2)
        #expect(out.logs.count == 1, "\(out.logs)")
    }

    @Test(.timeLimit(.minutes(1)))
    func aMalformedLineWithARecoverableIdIsFailedUnderThatId() async throws {
        let input = "{\"id\":9}\n{\"id\":5,\"op\":3}\n{\"op\":\"a\"}\n{\"id\":6,\"op\":\"a\"}\n"
        let out = try await runLoop(Data(input.utf8))
        #expect(out.lines.compactMap { $0["id"] as? Int } == [9, 5, 0, 6])
        #expect(out.lines.compactMap { $0["ok"] as? Bool } == [false, false, false, true])
        #expect(out.lines.first?["message"] as? String == "malformed request")
    }

    @Test(.timeLimit(.minutes(1)))
    func aMalformedLineIsAnsweredAfterTheEarlierSlowRequest() async throws {
        let input = "{\"id\":1,\"op\":\"slow\"}\nnot json\n{\"id\":3,\"op\":\"a\"}\n"
        let out = try await runLoop(Data(input.utf8))
        #expect(out.lines.compactMap { $0["id"] as? Int } == [1, 0, 3])
    }

    @Test(.timeLimit(.minutes(1)))
    func aBurstWithinTheQueueCapIsAnsweredInOrder() async throws {
        let count = WorkerLoop.maxQueued
        let input = (1...count).map { "{\"id\":\($0),\"op\":\"a\"}\n" }.joined()
        let out = try await runLoop(Data(input.utf8))
        #expect(out.lines.compactMap { $0["id"] as? Int } == Array(1...count))
    }

    @Test(.timeLimit(.minutes(1)))
    func aHungHandlerDoesNotKeepTheLoopAliveAfterStdinCloses() async throws {
        let stdin = Pipe(), stdout = Pipe()
        let logs = Logs()
        try stdin.fileHandleForWriting.write(contentsOf: Data("{\"id\":1,\"op\":\"hang\"}\n".utf8))
        try stdin.fileHandleForWriting.close()
        let started = ContinuousClock.now
        await WorkerLoop.run(
            input: stdin.fileHandleForReading, output: stdout.fileHandleForWriting, ops: HangingOps(),
            eofGrace: .milliseconds(200), log: { logs.add($0) }
        )
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        #expect(logs.all.contains { $0.contains("abandoning") })
    }

    @Test(.timeLimit(.minutes(1)))
    func aHungHandlerIsAbandonedEvenWithMoreRequestsQueued() async throws {
        let input = "{\"id\":1,\"op\":\"hang\"}\n{\"id\":2,\"op\":\"a\"}\n"
        let started = ContinuousClock.now
        let out = try await runLoop(Data(input.utf8), ops: HangingOps(), eofGrace: .milliseconds(200))
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        #expect(out.lines.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func stdinEOFIsObservedWithAHungHandlerAndSeveralQueuedRequests() async throws {
        let input = "{\"id\":1,\"op\":\"hang\"}\n" + (2...4).map { "{\"id\":\($0),\"op\":\"a\"}\n" }.joined()
        let started = ContinuousClock.now
        let out = try await runLoop(Data(input.utf8), ops: HangingOps(), eofGrace: .milliseconds(200))
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        #expect(out.lines.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func requestsBeyondTheQueueCapAreFailedAsBusyWithTheirOwnIds() async throws {
        let overflow = 5
        let total = 1 + WorkerLoop.maxQueued + overflow
        let input = "{\"id\":1,\"op\":\"hang\"}\n" + (2...total).map { "{\"id\":\($0),\"op\":\"a\"}\n" }.joined()
        let out = try await runLoop(Data(input.utf8), ops: HangingOps(), eofGrace: .milliseconds(200))
        let firstOverflow = total - overflow + 1
        #expect(out.lines.compactMap { $0["id"] as? Int } == Array(firstOverflow...total))
        #expect(out.lines.allSatisfy { $0["ok"] as? Bool == false && $0["message"] as? String == "worker busy" })
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedStdoutEndsTheLoopWithoutCrashing() async throws {
        signal(SIGPIPE, SIG_IGN)
        let stdin = Pipe(), stdout = Pipe()
        let logs = Logs()
        try stdout.fileHandleForReading.close()
        try stdin.fileHandleForWriting.write(contentsOf: Data("{\"id\":1,\"op\":\"a\"}\n{\"id\":2,\"op\":\"a\"}\n".utf8))
        // stdin stays open: the loop must end because the write failed, not because of EOF.
        await WorkerLoop.run(
            input: stdin.fileHandleForReading, output: stdout.fileHandleForWriting, ops: EchoOps(), log: { logs.add($0) }
        )
        #expect(logs.all.contains { $0.contains("stdout closed") })
        try stdin.fileHandleForWriting.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStdinReadErrorEndsTheLoopAndIsLogged() async throws {
        let stdout = Pipe()
        let logs = Logs()
        let bad = FileHandle(fileDescriptor: 9999, closeOnDealloc: false)
        await WorkerLoop.run(input: bad, output: stdout.fileHandleForWriting, ops: EchoOps(), log: { logs.add($0) })
        #expect(logs.all.contains { $0.contains("stdin read failed") })
    }

    @Test(.timeLimit(.minutes(1)))
    func aLineOfExactlyTheCapIsAnsweredAndOneByteOverIsDropped() async throws {
        let prefix = "{\"id\":1,\"op\":\""
        let suffix = "\"}"
        let pad = String(repeating: "x", count: 256 - prefix.utf8.count - suffix.utf8.count)
        let exact = prefix + pad + suffix
        #expect(exact.utf8.count == 256)
        let over = prefix + pad + "x" + suffix
        let input = exact + "\n" + over + "\n{\"id\":3,\"op\":\"a\"}\n"
        let out = try await runLoop(Data(input.utf8), maxLineBytes: 256)
        #expect(out.lines.compactMap { $0["id"] as? Int } == [1, 3])
        #expect(out.logs.count == 1, "\(out.logs)")
    }

    @Test(.timeLimit(.minutes(1)))
    func requestsAreHandledSeriallySoRepliesKeepArrivalOrderWhenAnEarlierOneIsSlower() async throws {
        let input = "{\"id\":1,\"op\":\"slow\"}\n{\"id\":2,\"op\":\"fast\"}\n{\"id\":3,\"op\":\"fast\"}\n"
        let out = try await runLoop(Data(input.utf8))
        #expect(out.lines.compactMap { $0["id"] as? Int } == [1, 2, 3])
    }

    @Test(.timeLimit(.minutes(1)))
    func anOversizeLineIsDroppedAndLoggedWithoutDisturbingTheNext() async throws {
        let big = String(repeating: "x", count: 5000)
        let input = "{\"id\":1,\"op\":\"\(big)\"}\n{\"id\":2,\"op\":\"a\"}\n"
        let out = try await runLoop(Data(input.utf8), maxLineBytes: 1024)
        #expect(out.lines.compactMap { $0["id"] as? Int } == [2])
        #expect(out.logs.count == 1, "\(out.logs)")
    }

    @Test func theLineCapIs32MiB() {
        #expect(WorkerLoop.maxLineBytes == 32 << 20)
    }

    @Test(.timeLimit(.minutes(1)))
    func blankLinesAndCarriageReturnsAreTolerated() async throws {
        let out = try await runLoop(Data("\n  \n{\"id\":4,\"op\":\"a\"}\r\n".utf8))
        #expect(out.lines.compactMap { $0["id"] as? Int } == [4])
    }

    @Test func replyJSONOmitsAbsentFields() throws {
        let data = try JSONEncoder().encode(WorkerReply.success(3))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["id", "ok"])
    }
}

@Suite(.timeLimit(.minutes(1))) struct LineSplitterTests {
    @Test func splitsAcrossChunkBoundaries() {
        var splitter = LineSplitter(maxLineBytes: 100)
        #expect(splitter.feed(Data("ab".utf8)).isEmpty)
        #expect(splitter.feed(Data("c\nde".utf8)) == [.line(Data("abc".utf8))])
        #expect(splitter.finish() == .line(Data("de".utf8)))
    }

    @Test func anUnterminatedOversizeTailIsReportedOnceAndNotRedeliveredAtEOF() {
        var splitter = LineSplitter(maxLineBytes: 4)
        #expect(splitter.feed(Data("abcdefgh".utf8)) == [.oversized])
        #expect(splitter.finish() == nil)
    }

    @Test func aLineOfExactlyTheCapIsAcceptedAndOneByteOverIsOversize() {
        var splitter = LineSplitter(maxLineBytes: 4)
        #expect(splitter.feed(Data("abcd\nabcde\n".utf8)) == [.line(Data("abcd".utf8)), .oversized])
        var chunked = LineSplitter(maxLineBytes: 4)
        #expect(chunked.feed(Data("abcd".utf8)).isEmpty)
        #expect(chunked.feed(Data("\n".utf8)) == [.line(Data("abcd".utf8))])
        #expect(chunked.feed(Data("abcd".utf8)).isEmpty)
        #expect(chunked.finish() == .line(Data("abcd".utf8)))
    }

    @Test func oversizeIsReportedOnceAcrossChunksThenRecovers() {
        var splitter = LineSplitter(maxLineBytes: 4)
        var all = splitter.feed(Data("abc".utf8))
        all += splitter.feed(Data("defgh".utf8))
        all += splitter.feed(Data("ij\nok\n".utf8))
        #expect(all == [.oversized, .line(Data("ok".utf8))])
        #expect(splitter.finish() == nil)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@Suite(.timeLimit(.minutes(1))) struct WorkerOpTableTests {
    private func table(loader: @escaping @Sendable () -> LoadedFrameworks? = { nil }) -> WorkerOpTable {
        WorkerOpTable(developerDir: "/Applications/Xcode.app/Contents/Developer", loader: loader)
    }

    @Test func unknownOpFails() async {
        let reply = await table().handle(WorkerRequest(id: 5, op: "frobnicate"))
        #expect(reply == .failure(5, "unknown op"))
    }

    @Test func helloWithNothingFoundHasEmptyCapabilitiesAndTheDeveloperDir() async {
        let reply = await table().handle(WorkerRequest(id: 1, op: "hello"))
        #expect(reply.ok)
        #expect(reply.result?["capabilities"] == "")
        #expect(reply.result?["xcode"] == "/Applications/Xcode.app/Contents/Developer")
    }

    @Test func registeredOpsAndProbesExtendTheTable() async {
        let extended = table()
            .registering("ping") { .success($0.id, ["pong": "1"]) }
            .probing(CapabilityProbe(name: "hid") { _ in true })
            .probing(CapabilityProbe(name: "framebuffer") { _ in true })
            .probing(CapabilityProbe(name: "rotation") { _ in false })
            .probing(CapabilityProbe(name: "notACapability") { _ in true })
        #expect(await extended.handle(WorkerRequest(id: 2, op: "ping")).result?["pong"] == "1")
        let hello = await extended.handle(WorkerRequest(id: 3, op: "hello"))
        #expect(hello.result?["capabilities"] == "framebuffer,hid")
    }

    @Test func probeWithAnUnloadableFrameworkSetNeverCrashes() {
        let probes = Capabilities.names.map { name in CapabilityProbe(name: name) { $0 != nil } }
        #expect(Capabilities.probe(loader: { nil }, probes: probes).isEmpty)
        #expect(Capabilities.probe(loader: { nil }, probes: []).isEmpty)
    }

    @Test func candidatePathsNameBothSimulatorKitLocationsAndCoreSimulator() {
        let paths = FrameworkLoader.candidatePaths(developerDir: "/X/Contents/Developer/")
        #expect(paths.contains("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"))
        #expect(paths.contains("/X/Contents/Developer/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit"))
        #expect(paths.contains("/X/Contents/Developer/../SharedFrameworks/SimulatorKit.framework/SimulatorKit"))
    }

    @Test func loadingFromANonexistentDeveloperDirDoesNotCrash() {
        _ = FrameworkLoader.load(developerDir: "/nonexistent/dir")
    }

    @Test func anEmptyDeveloperDirProbesOnlyCoreSimulator() {
        #expect(FrameworkLoader.candidatePaths(developerDir: "") == [FrameworkLoader.coreSimulatorPath])
    }

    @Test func theDeveloperDirIsResolvedLazilyOnceOnTheFirstHello() async {
        let calls = Counter()
        let table = WorkerOpTable(resolver: { calls.bump(); return "/X/Developer" }, loader: { nil })
        #expect(calls.value == 0)
        _ = await table.handle(WorkerRequest(id: 1, op: "nope"))
        #expect(calls.value == 0)
        let first = await table.handle(WorkerRequest(id: 2, op: "hello"))
        let second = await table.handle(WorkerRequest(id: 3, op: "hello"))
        #expect(first.result?["xcode"] == "/X/Developer" && second.result?["xcode"] == "/X/Developer")
        #expect(calls.value == 1)
    }

    @Test func frameworksAreLoadedOnceAcrossOps() async {
        let resolves = Counter(), loads = Counter()
        let table = WorkerOpTable(resolver: { resolves.bump(); return "/X/Developer" }, loader: { loads.bump(); return nil })
            .registering("ping") { .success($0.id) }
        _ = await table.handle(WorkerRequest(id: 1, op: "ping"))
        _ = await table.handle(WorkerRequest(id: 2, op: "hello"))
        _ = await table.handle(WorkerRequest(id: 3, op: "hello"))
        _ = await table.handle(WorkerRequest(id: 4, op: "ping"))
        #expect(resolves.value == 1)
        #expect(loads.value == 1)
    }

    @Test func developerDirectoryIsEmptyOrAbsolute() {
        let dir = DeveloperDirectory.resolve()
        #expect(dir.isEmpty || dir.hasPrefix("/"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ReplyWriterTests {
    @Test func aPoseEventIsOneIdlessLineWithTheWireShape() throws {
        let pipe = Pipe()
        let writer = ReplyWriter(pipe.fileHandleForWriting)
        writer.emit(WorkerPoseEvent(degrees: 90, screen: "inner", angle: 180))
        try pipe.fileHandleForWriting.close()
        let data = try #require(try pipe.fileHandleForReading.readToEnd())
        #expect(String(decoding: data, as: UTF8.self) == #"{"angle":180,"degrees":90,"event":"pose","screen":"inner"}"# + "\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsAndRepliesNeverShareALine() async throws {
        let stdin = Pipe(), stdout = Pipe()
        let writer = ReplyWriter(stdout.fileHandleForWriting)
        let requests = (1...50).map { #"{"id":\#($0),"op":"hello","udid":"u","args":{}}"# + "\n" }.joined()
        let feeder = Task.detached {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(requests.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let emitter = Task.detached {
            for index in 0..<200 { writer.emit(WorkerPoseEvent(degrees: (index % 4) * 90, screen: "cover", angle: 0)) }
        }
        // EOF comes right after the 50 requests: a 500 ms grace abandoned replies on a loaded CI runner (#1234).
        await WorkerLoop.run(input: stdin.fileHandleForReading, output: stdout.fileHandleForWriting, writer: writer,
                             ops: EchoOps(), eofGrace: TestTiming.beyondTheTimeLimit, log: { _ in })
        await feeder.value
        await emitter.value
        try stdout.fileHandleForWriting.close()
        let data = try #require(try stdout.fileHandleForReading.readToEnd())
        let lines = try data.split(separator: 0x0A).map { try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
        #expect(lines.count == 250)
        #expect(lines.filter { $0["event"] as? String == "pose" }.allSatisfy { $0["id"] == nil })
        #expect(lines.filter { $0["id"] != nil }.count == 50)
    }

    @Test func aBrokenOutputIsLoggedOnceAndNeverThrows() throws {
        let pipe = Pipe()
        let logs = Logs()
        let writer = ReplyWriter(pipe.fileHandleForWriting, log: { logs.add($0) })
        try pipe.fileHandleForWriting.close()      // EBADF on write (not SIGPIPE)
        writer.emit(WorkerPoseEvent(degrees: 0, screen: "cover", angle: 0))
        writer.emit(WorkerPoseEvent(degrees: 90, screen: "cover", angle: 0))
        #expect(logs.all.count == 1)
    }
}
