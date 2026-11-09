import Foundation
import PercolatorProtocol
import Synchronization

/// Per-connection stream bookkeeping types of `DaemonServer`, and the agent event forwarder.
extension DaemonServer {
    /// Set by a terminal forwarder once it has delivered `.closed` (the terminal was removed). The connection loop sweeps
    /// marked streams away on its next frame, so a long-lived connection doesn't keep entries for terminals that are gone.
    final class TerminalStreamClosed: Sendable {
        private let flag = Mutex(false)
        func mark() { flag.withLock { $0 = true } }
        var isMarked: Bool { flag.withLock { $0 } }
    }

    /// `unsub session:<id>`: cancels `streams[session]` and puts a stand-in in its place that ends once it does (a later
    /// subscribe takes over from the stand-in, like after an unsubscribe). nil: nothing was streaming.
    static func standIn(for session: SessionID, in streams: inout [SessionID: Task<Void, Never>]) -> Task<Void, Never>? {
        guard let previous = streams[session] else { return nil }
        previous.cancel()
        let standIn = Task { await previous.value }
        streams[session] = standIn
        return standIn
    }

    /// A terminal input frame bigger than a client ever sends (`DaemonClient.sendInput` cuts at `TerminalData.maxChunk`).
    struct OversizedInput: Error {}

    /// One agent's stream task on a connection (a `follow`, or an unsubscribe's stand-in) and a latch that opens once the
    /// task, and every stream it replaced, is past `conversations.subscribe`. A cold subscribe (store lookups, transcript
    /// rebuild) ignores cancellation and may take long; after it a task only sends or waits on cancellation-aware work, so
    /// only from then on can a stop timeout tell a peer that stopped reading: a replacing request waits for the latch
    /// with no timeout (cancelling the task still passes down the chain), then `settle`s the task. Connection teardown
    /// cancels these unstructured tasks but never awaits them, so the latch's unbounded wait cannot hold teardown.
    struct AgentStream: Sendable {
        let task: Task<Void, Never>
        let subscribed: Latch
    }

    /// A one-shot gate: `wait` returns once `open` has been called (at once if it already was). `wait` ignores
    /// cancellation; an `AgentStream` always opens its latch, at the latest when its task ends.
    final class Latch: Sendable {
        private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

        func open() {
            let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                guard !state.open else { return [] }
                state.open = true
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters { waiter.resume() }
        }

        func wait() async {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let isOpen = state.withLock { state in
                    if !state.open { state.waiters.append(waiter) }
                    return state.open
                }
                if isOpen { waiter.resume() }
            }
        }
    }

    /// Sends one agent's events until its stream ends. An event too big for a frame goes out as `truncated` (same seq).
    /// A stream the hub ended (the client fell behind, or the agent was removed) ends with `streamDropped`, and only this
    /// agent's stream ends. A transport failure drops the connection.
    static func forward(_ events: AsyncStream<AgentStreamEvent>, of agent: AgentID, after seq: UInt64, on connection: any FrameTransport) async {
        var last = seq
        do {
            for await event in events {
                try await connection.send(streamFrame(event, maxPayloadLength: connection.maxPayloadLength))
                last = event.seq
            }
            // Cancelled: replaced, unsubscribed or torn down; the request that did it answers for it.
            guard !Task.isCancelled else { return }
            let drop = StreamDrop(reason: "The daemon ended this conversation stream; resubscribe for a fresh snapshot")
            try await connection.send(Envelope.stream(AgentStreamEvent(agentID: agent, seq: last, event: .streamDropped(drop))).frame())
        } catch {
            connection.cancel()
        }
    }

    /// `event` as a frame, or a `truncated` stand-in with the same seq when it wouldn't fit one or the transport's
    /// `maxPayloadLength` (a remote link's is below the frame cap).
    static func streamFrame(_ event: AgentStreamEvent, maxPayloadLength: Int) throws -> Frame {
        let frame = try Envelope.stream(event).frame()
        guard !FrameCodec.fits(frame) || frame.payload.count > maxPayloadLength else { return frame }
        let notice = TruncatedEvent(kind: event.event.kind, size: frame.payload.count)
        return try Envelope.stream(AgentStreamEvent(agentID: event.agentID, seq: event.seq, event: .truncated(notice))).frame()
    }
}

extension DaemonServer {
    /// Sends a response, swapping in an error if it's too big for one frame (or for the transport's payload limit) so the requester isn't left waiting.
    /// Returns false when it had to swap.
    @discardableResult
    static func send(_ response: Response, id: UInt64, on connection: any FrameTransport) async throws -> Bool {
        var frame = try Envelope.response(id: id, response).frame()
        // The swapped-in failure is a few hundred bytes: assumes every transport's limit is at least that.
        let fits = FrameCodec.fits(frame) && frame.payload.count <= connection.maxPayloadLength
        if !fits {
            let failure = ProtocolError(code: .internalError, message: "Response exceeds the maximum frame size")
            frame = try Envelope.response(id: id, .failure(failure)).frame()
        }
        try await connection.send(frame)
        return fits
    }
}
