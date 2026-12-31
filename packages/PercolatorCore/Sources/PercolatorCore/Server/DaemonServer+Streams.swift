import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Per-connection stream bookkeeping types of `DaemonServer`, an agent stream's `follow` and `settle`, and the agent event forwarder.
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
    static func standIn<Key: Hashable>(for session: Key, in streams: inout [Key: Task<Void, Never>]) -> Task<Void, Never>? {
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

    /// One `agent.subscribe`: subscribes (off the read loop), retires the stream it replaces, answers with the snapshot,
    /// then forwards events. A failed subscribe answers with its error, leaves the previous stream running and stands in
    /// for it: cancelling this task cancels that one, and this task ends when it does. Opens `subscribed` once past its
    /// subscribe and the replaced stream's.
    static func follow(
        _ agent: AgentID, leavingOutResults: Bool = false, requestID: UInt64, replacing previous: AgentStream?, subscribed: Latch,
        conversations: any ConversationSubscribing, on connection: any FrameTransport, stopTimeout: Duration,
        clock: any Clock<Duration> = ContinuousClock()
    ) async {
        defer { subscribed.open() }
        await withTaskCancellationHandler {
            let subscription: (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
            // Ended once the snapshot is sent (or the subscribe failed or was superseded).
            var signpost: OSSignpostIntervalState? = Perf.daemon.beginInterval(Perf.Name.agentSubscribe, id: Perf.daemon.makeSignpostID())
            func endSignpost() {
                if let state = signpost { Perf.daemon.endInterval(Perf.Name.agentSubscribe, state) }
                signpost = nil
            }
            defer { endSignpost() }
            do {
                subscription = try await conversations.subscribe(agent, leavingOutResults: leavingOutResults)
            } catch {
                await previous?.subscribed.wait()
                subscribed.open()
                let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
                do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
                endSignpost()
                // Repeated failing resubscribes chain stand-ins, each awaiting the one before, down to the live stream.
                await previous?.task.value
                return
            }
            await previous?.subscribed.wait()
            subscribed.open()
            // The replaced stream must be fully done (no send in flight) before the snapshot goes out, or one of its stale
            // events could land after it. A waiter cancelled by a newer request still answers this one (the replaced
            // stream has ended either way); a timeout has cancelled the connection.
            previous?.task.cancel()
            guard await settle(previous?.task, within: stopTimeout, clock: clock, onTimeout: { connection.cancel() }) || Task.isCancelled else { return }
            do {
                // A snapshot too big for a frame went out as an error: nothing to follow.
                guard try await send(.conversation(subscription.snapshot), id: requestID, on: connection) else { return }
            } catch {
                connection.cancel()
                return
            }
            endSignpost()
            // Superseded while subscribing: the snapshot answered the request, but a newer request owns the agent now.
            guard !Task.isCancelled else { return }
            await forward(subscription.events, of: agent, after: subscription.snapshot.seq, on: connection)
        } onCancel: {
            previous?.task.cancel()
        }
    }

    /// Waits for `task` (a replaced agent stream) to finish and returns true when it did within `timeout`. After `timeout`
    /// it runs `onTimeout` (the server cancels the connection, which fails a send stuck on a peer that stopped reading) and
    /// returns false. If the waiting task is cancelled, the timeout is abandoned (`onTimeout` doesn't run) and it returns
    /// false, unless the task finished first. Either way it returns only once the task has ended. `clock` times `timeout`.
    static func settle(
        _ task: Task<Void, Never>?, within timeout: Duration, clock: any Clock<Duration> = ContinuousClock(),
        onTimeout: @escaping @Sendable () -> Void
    ) async -> Bool {
        guard let task else { return true }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await task.value
                return true
            }
            group.addTask {
                do { try await clock.sleep(for: timeout) } catch { return false }
                onTimeout()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Sends one agent's events until its stream ends. Deltas published while a send is in flight arrive merged
    /// (`ConversationHub.mergeDelta`). An event too big for a frame goes out as `truncated` (same seq).
    /// A stream the hub ended (the client fell behind, or the agent was removed) ends with `streamDropped`, and only this
    /// agent's stream ends. A transport failure drops the connection.
    static func forward(_ events: AsyncStream<AgentStreamEvent>, of agent: AgentID, after seq: UInt64, on connection: any FrameTransport) async {
        var last = seq
        do {
            for await event in events {
                try await connection.send(streamFrame(event, maxPayloadLength: connection.maxPayloadLength))
                Perf.daemon.emitEvent(Perf.Name.agentSend)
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
