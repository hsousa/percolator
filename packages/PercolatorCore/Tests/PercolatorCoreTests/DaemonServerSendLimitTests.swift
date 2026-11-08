import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

private final class RecordingTransport: FrameTransport, @unchecked Sendable {
    let frames = AsyncThrowingStream<Frame, any Error> { _ in }
    let maxPayloadLength: Int
    private let lock = NSLock()
    private var sentFrames: [Frame] = []
    init(maxPayloadLength: Int) { self.maxPayloadLength = maxPayloadLength }
    var sent: [Frame] { lock.withLock { sentFrames } }
    func start() async throws {}
    func send(_ frame: Frame) async throws { lock.withLock { sentFrames.append(frame) } }
    func cancel() {}
}

private struct DefaultLimitTransport: FrameTransport {
    let frames = AsyncThrowingStream<Frame, any Error> { _ in }
    func start() async throws {}
    func send(_ frame: Frame) async throws {}
    func cancel() {}
}

@Suite(.timeLimit(.minutes(1))) struct DaemonServerSendLimitTests {
    /// A failure response whose frame payload is exactly `payload` bytes.
    private func response(payload: Int) throws -> Response {
        let base = try Envelope.response(id: 1, .failure(ProtocolError(code: .invalidRequest, message: ""))).frame().payload.count
        let padded = Response.failure(ProtocolError(code: .invalidRequest, message: String(repeating: "x", count: payload - base)))
        #expect(try Envelope.response(id: 1, padded).frame().payload.count == payload)
        return padded
    }

    private func assertSwapped(_ transport: RecordingTransport) throws {
        let frame = try #require(transport.sent.first)
        guard case let .response(id, .failure(error)) = try Envelope(frame: frame) else {
            Issue.record("not a failure response")
            return
        }
        #expect(id == 1 && error.code == .internalError && error.message == "Response exceeds the maximum frame size")
    }

    @Test func overTransportLimitSwapsInInternalError() async throws {
        let transport = RecordingTransport(maxPayloadLength: 100)
        let fits = try await DaemonServer.send(response(payload: 150), id: 1, on: transport)
        #expect(!fits)
        #expect(transport.sent.count == 1)
        try assertSwapped(transport)
    }

    @Test func exactlyAtTheLimitPasses() async throws {
        let transport = RecordingTransport(maxPayloadLength: 200)
        let original = try response(payload: 200)
        #expect(try await DaemonServer.send(original, id: 1, on: transport))
        #expect(transport.sent.first?.payload.count == 200)
        let over = RecordingTransport(maxPayloadLength: 199)
        #expect(try await !DaemonServer.send(original, id: 1, on: over))
        try assertSwapped(over)
    }

    @Test func aLimitAbove16MiBCannotWidenTheFrameCap() async throws {
        let transport = RecordingTransport(maxPayloadLength: Int.max)
        let huge = Response.failure(ProtocolError(code: .invalidRequest, message: String(repeating: "x", count: FrameCodec.maxFrameLength)))
        #expect(try await !DaemonServer.send(huge, id: 1, on: transport))
        try assertSwapped(transport)
    }

    /// Agent stream forwarding honours the transport's limit (a remote link's is below the frame cap): an event over it
    /// goes out as `truncated` with the same seq.
    @Test func agentEventsOverTheTransportLimitAreTruncated() async throws {
        let transport = RecordingTransport(maxPayloadLength: 500)
        let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        feed.yield(AgentStreamEvent(agentID: agent, seq: 1, event: .unrecognized(.string(String(repeating: "x", count: 2000)))))
        feed.yield(AgentStreamEvent(agentID: agent, seq: 2, event: .userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))))
        feed.finish()
        await DaemonServer.forward(events, of: agent, after: 0, on: transport)
        let sent = transport.sent
        try #require(sent.count == 3)
        #expect(sent.allSatisfy { $0.payload.count <= 500 })
        guard case let .stream(first) = try Envelope(frame: sent[0]), case .truncated = first.event else {
            Issue.record("expected a truncated stand-in"); return
        }
        #expect(first.seq == 1)
        guard case let .stream(second) = try Envelope(frame: sent[1]), case .userMessage = second.event else {
            Issue.record("expected the small event as is"); return
        }
        #expect(second.seq == 2)
    }

    @Test func defaultLimitIsTheFrameCap() {
        #expect(DefaultLimitTransport().maxPayloadLength == FrameCodec.maxFrameLength - 1)
    }
}
