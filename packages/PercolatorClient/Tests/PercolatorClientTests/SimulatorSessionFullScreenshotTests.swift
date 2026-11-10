import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorSessionFullScreenshotTests {
    private static let session = SimulatorSessionTests.session
    private static let udid = SimulatorSessionTests.udid
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let method = "simulator.screenshot.read"

    private func make(_ source: FakeSimulatorSource, udid: String? = udid) -> SimulatorSession {
        SimulatorSession(key: SimulatorKey(session: Self.session, udid: udid), source: { source }, backoff: .standard,
                         sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    private static func png(_ count: Int) -> Data {
        Data(signature + (0..<(count - signature.count)).map { UInt8($0 % 251) })
    }

    private func capture(_ data: Data) -> SimulatorFullCapture { SimulatorFullCapture(id: "cap", size: data.count, path: "/x.png") }

    private func chunks(of data: Data, size: Int) -> [Response] {
        stride(from: 0, to: data.count, by: size).map {
            .simulatorScreenshotChunk(SimulatorScreenshotChunk(data: data.subdata(in: $0..<min($0 + size, data.count)), total: data.count))
        }
    }

    private func offsets(_ source: FakeSimulatorSource) -> [Int] {
        source.requests.compactMap { if case .simulatorScreenshotRead(let params) = $0 { params.offset } else { nil } }
    }

    @Test func reassemblesChunksInOrder() async throws {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let data = Self.png(25)
        for response in chunks(of: data, size: 10) { source.answerNext(Self.method, with: response) }
        let result = try await session.fullScreenshot(capture(data), chunkBytes: 10)
        #expect(result == data)
        #expect(offsets(source) == [0, 10, 20])
        #expect(source.requests.first == .simulatorScreenshotRead(SimulatorScreenshotReadParams(
            sessionID: Self.session, udid: Self.udid, id: "cap", offset: 0, length: 10)))
        await session.stop()
    }

    @Test func totalMismatchThrows() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let data = Self.png(20)
        source.answer(Self.method, with: .simulatorScreenshotChunk(SimulatorScreenshotChunk(data: data.prefix(10), total: 99)))
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fullScreenshot(capture(data), chunkBytes: 10) }
        await session.stop()
    }

    @Test func emptyChunkBeforeTheEndThrowsWithoutLooping() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let data = Self.png(20)
        source.answer(Self.method, with: .simulatorScreenshotChunk(SimulatorScreenshotChunk(data: Data(), total: data.count)))
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fullScreenshot(capture(data), chunkBytes: 10) }
        #expect(offsets(source) == [0])
        await session.stop()
    }

    @Test func badSignatureThrows() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let data = Data(repeating: 7, count: 20)
        for response in chunks(of: data, size: 10) { source.answerNext(Self.method, with: response) }
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fullScreenshot(capture(data), chunkBytes: 10) }
        await session.stop()
    }

    @Test func daemonErrorPropagates() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        source.answer(Self.method, with: .failure(ProtocolError(code: .notFound, message: "gone")))
        await #expect(throws: ProtocolError.self) { try await session.fullScreenshot(capture(Self.png(20)), chunkBytes: 10) }
        await session.stop()
    }

    @Test func wrongAnswerKindThrows() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fullScreenshot(capture(Self.png(20)), chunkBytes: 10) }
        await session.stop()
    }

    /// Waits (5 ms steps, at most 2 s) until the fake recorded a chunk request; records an issue otherwise.
    private func waitForFirstRequest(_ source: FakeSimulatorSource) async throws {
        for _ in 0..<400 {
            if !offsets(source).isEmpty { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("no chunk request was sent")
    }

    @Test func cancellationSendsNothingFurther() async throws {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let data = Self.png(30)
        let responses = chunks(of: data, size: 10)
        source.holdNext(Self.method)
        for response in responses { source.answerNext(Self.method, with: response) }
        let capture = capture(data)
        let task = Task { try await session.fullScreenshot(capture, chunkBytes: 10) }
        // The first request is held after being recorded; cancelling it must end the loop with nothing further sent.
        try await waitForFirstRequest(source)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(offsets(source) == [0])
        await session.stop()
    }

    @Test func cancellationBetweenChunksSendsNothingFurther() async throws {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let data = Self.png(30)
        source.holdNext(Self.method)
        // The held request ignores cancellation, so the first chunk is delivered after the cancel: only the check
        // between chunks can stop the loop.
        source.ignoreCancellation(Self.method)
        for response in chunks(of: data, size: 10) { source.answerNext(Self.method, with: response) }
        let capture = capture(data)
        let task = Task { try await session.fullScreenshot(capture, chunkBytes: 10) }
        try await waitForFirstRequest(source)
        task.cancel()
        source.releaseHeld()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(offsets(source) == [0])
        await session.stop()
    }

    @Test func hostileSizesAndChunkSizesSendNothing() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        let sizes = [Int.max, SimulatorFullCapture.maxSize + 1, 0, -1]
        for size in sizes {
            let full = SimulatorFullCapture(id: "cap", size: size, path: "/x.png")
            await #expect(throws: ClientError.unexpectedResponse) { try await session.fullScreenshot(full, chunkBytes: 10) }
        }
        for chunkBytes in [0, -1] {
            await #expect(throws: ClientError.unexpectedResponse) {
                try await session.fullScreenshot(SimulatorFullCapture(id: "cap", size: 20, path: "/x.png"), chunkBytes: chunkBytes)
            }
        }
        // (`start` itself sends an attach; no chunk request may exist.)
        #expect(offsets(source).isEmpty)
        await session.stop()
    }

    @Test func maxSizeIsAccepted() async throws {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        source.holdNext(Self.method)
        let full = SimulatorFullCapture(id: "cap", size: SimulatorFullCapture.maxSize, path: "/x.png")
        let task = Task { try await session.fullScreenshot(full) }
        try await waitForFirstRequest(source)
        #expect(offsets(source) == [0])
        task.cancel()
        _ = try? await task.value
        await session.stop()
    }

    @Test func noUDIDRefuses() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source, udid: nil)
        session.start()
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fullScreenshot(capture(Self.png(20)), chunkBytes: 10) }
        await #expect(throws: ClientError.unexpectedResponse) { try await session.screenshotChunk(id: "cap", offset: 0, length: 1) }
        #expect(source.methods.isEmpty)
        await session.stop()
    }
}
