import CoreGraphics
import Foundation
import PercolatorProtocol
import Synchronization

public enum BrowserMediaLaneState: Equatable, Sendable {
    case idle, starting, streaming
    /// The daemon ended the stream (`browser.media.ended`), or the lane was closed locally (`.detached`).
    case ended(BrowserMediaEndReason)
    /// The connection went away (the daemon dropped the stream with it): re-attach on the next connection.
    case connectionLost
    /// Another lane opened on this stream id on this connection (a newer attach of the tab): nothing to do here.
    case superseded
    /// The decoder never decoded again: `rebuildLimit` re-creations in a row with no successful decode. The lane sent
    /// `stop(.normal)` (the daemon detaches); the session shows `.failed`.
    case decoderFailed
}

/// Client end of one browser media stream (#317): acks every current-epoch frame at receipt (the daemon's rate control reads the ack
/// latency), decodes in seq order (buffer <= `maxBuffered` frames / `maxGap`, then dropped + keyframe request),
/// keyframe requests at most one per `keyframeInterval`.
///
/// Two stages: the inbox pump (this actor) acks, orders and gates frames and never awaits the sink; a decode task
/// feeds the sink in order (`configure`/`decode` never concurrent). A frame is acked once received whole, before any
/// decode, so a slow decode never shows up as network latency. Frames before an accepted `config` of the lane's epoch
/// or of another epoch are not acked (stragglers); late ones (older than the next expected seq: duplicates, a hole
/// already jumped) are acked, never decoded (the daemon ignores duplicate/unknown acks). Recovery: while a
/// keyframe is needed (start, a drop, a decode failure) only keyframes decode; a refresh frame (LTR-referenced) decodes
/// and may jump a hole only while no keyframe is needed (it references frames this decoder holds). Decode failure:
/// keyframe request (rate-limited), consecutive `failureLimit` failures re-create the decoder (`configure` again with
/// the last config) and keep asking for a keyframe; `rebuildLimit` re-creations with no decode in between end the lane
/// `.decoderFailed`. The lane never restarts its epoch: the daemon's epoch comes from the
/// attach (a new epoch = a new attach).
public actor BrowserMediaLane {
    public static let maxBuffered = 240
    public static let maxGap: Duration = .seconds(1)
    public static let keyframeInterval: Duration = .milliseconds(500)
    /// Consecutive decode failures that re-create the decoder.
    static let failureLimit = 3
    /// Decoder re-creations in a row with no successful decode past which the lane gives up (`.decoderFailed`).
    static let rebuildLimit = 5
    /// Frames handed to the decoder and not decoded yet past which everything is dropped (a full buffer drains at once).
    static let maxQueuedDecodes = 2 * maxBuffered

    public nonisolated let streamID: UInt32
    public nonisolated let epoch: UInt32
    public nonisolated let states: AsyncStream<BrowserMediaLaneState>

    private enum Inbox: Sendable {
        case wire(SimulatorLaneMessage)
        case gapExpired(Int)
        /// The sink decoded a still; or its turn to show came while the stream was starting over.
        case prepared(Still)
    }

    private enum Job: Sendable {
        /// `again`: a fresh decoder for the same stream, whose shown still stays right.
        case configure(SimulatorLaneConfig, again: Bool, generation: Int)
        case decode(SimulatorEncodedFrame, content: UInt32?, generation: Int)
        case show(Still, generation: Int)
    }

    /// A decoded still; `id` counts them in this lane.
    private struct Still: Sendable {
        let id: Int
        let content: UInt32
        let image: CGImage
    }

    /// A frame and the content id it came with.
    private struct Incoming {
        let frame: SimulatorEncodedFrame
        let content: UInt32?
    }

    private enum Outcome { case decoded, failed, skipped }

    private let sink: any SimulatorFrameSink
    private let clock: any Clock<Duration>
    private let elapsed: @Sendable () -> Duration
    private let receiptClock: @Sendable () -> UInt64
    private let send: @Sendable (SimulatorLaneMessage) async -> Void
    private nonisolated let statesContinuation: AsyncStream<BrowserMediaLaneState>.Continuation
    private nonisolated let inbox: AsyncStream<Inbox>.Continuation
    private nonisolated let jobs: AsyncStream<Job>.Continuation
    private nonisolated let published = Mutex(BrowserMediaLaneState.idle)
    private nonisolated let finished = Mutex(false)
    /// Jobs of an older generation are skipped by the decode task (a config, a drop or the end retired them).
    private nonisolated let liveGeneration = Mutex(0)
    private nonisolated let gapTask = Mutex<Task<Void, Never>?>(nil)

    private var state = BrowserMediaLaneState.idle
    private var config: SimulatorLaneConfig?
    /// The next seq to decode; nil = none known (waiting for a keyframe to start from).
    private var expected: UInt32?
    private var buffer: [UInt32: Incoming] = [:]
    private var needKey = true
    private var lastKeyframeRequest: Duration?
    private var failures = 0
    private var rebuildsWithoutDecode = 0
    private var queuedDecodes = 0
    private var generation = 0
    private var gapToken = 0
    private var assembly = BrowserStillAssembly()
    private var lastStill = 0
    /// Prepared, not shown yet: it shows only while the newest frame received is of its content.
    private var readyStill: Still?
    private var newest: (seq: UInt32, content: UInt32?)?

    public init(streamID: UInt32, epoch: UInt32, sink: any SimulatorFrameSink, clock: any Clock<Duration> = ContinuousClock(),
                receiptClock: @escaping @Sendable () -> UInt64, send: @escaping @Sendable (SimulatorLaneMessage) async -> Void) {
        self.streamID = streamID
        self.epoch = epoch
        self.sink = sink
        self.clock = clock
        elapsed = Self.stopwatch(clock)
        self.receiptClock = receiptClock
        self.send = send
        let (states, statesContinuation) = AsyncStream<BrowserMediaLaneState>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.states = states
        self.statesContinuation = statesContinuation
        statesContinuation.yield(.idle)
        let (messages, inbox) = AsyncStream<Inbox>.makeStream()
        self.inbox = inbox
        let (jobStream, jobs) = AsyncStream<Job>.makeStream()
        self.jobs = jobs
        // Both end when `end`/`finish` finishes their streams (closeBrowserMediaLane, the ended envelope, connection
        // loss and replacement all do), or when the lane is released.
        Task { [weak self] in
            for await message in messages {
                guard let self else { return }
                await self.receive(message)
            }
        }
        Task { [weak self, sink] in
            // What the shown still is of. The daemon's config makes any still old (content ids may start again), so does a
            // new lane on the same sink.
            var shown: UInt32?
            var fresh = true
            for await job in jobStream {
                guard let self else { return }
                switch job {
                case let .configure(config, again, generation):
                    guard self.isLive(generation) else { continue }
                    if !again { fresh = true }
                    await sink.configure(config)
                case let .show(still, generation):
                    guard self.isLive(generation) else {
                        // The host sends a page's still once: it waits for the keyframe that starts the stream again.
                        self.inbox.yield(.prepared(still))
                        continue
                    }
                    await sink.showStill(still.image)
                    shown = still.content
                    fresh = false
                case let .decode(frame, content, generation):
                    guard self.isLive(generation) else {
                        await self.jobDone(.skipped, keyframe: frame.keyframe, generation: generation)
                        continue
                    }
                    let ok = await sink.decode(frame)
                    // Once the newer page is in: hiding first would show the older video.
                    if ok, fresh || (shown != nil && shown != content) {
                        await sink.hideStill()
                        shown = nil
                        fresh = false
                    }
                    await self.jobDone(ok ? .decoded : .failed, keyframe: frame.keyframe, generation: generation)
                }
            }
        }
    }

    private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// The latest state (readable without awaiting the actor).
    public nonisolated var currentState: BrowserMediaLaneState { published.withLock { $0 } }

    /// Queues a message (called by the connection's reader; never suspends it).
    public nonisolated func enqueue(_ message: SimulatorLaneMessage) { inbox.yield(.wire(message)) }

    /// Sends `start{laneVersion, epoch, 0, [.h264]}` once (later calls, or after the end, send nothing).
    public func start() async {
        guard !isFinished, state == .idle else { return }
        setState(.starting)
        await send(.start(version: SimulatorLaneMessage.laneVersion, epoch: epoch, maxLongSide: 0, codecPrefs: [.h264]))
    }

    /// Local close of a lane still owning its stream: `stop(.normal)` (the daemon detaches) when started and not ended.
    func sendStop() async {
        guard !isFinished else { return }
        switch state {
        case .starting, .streaming: await send(.stop(.normal))
        case .idle, .ended, .connectionLost, .superseded, .decoderFailed: return
        }
    }

    /// From the envelope / a local close: state `.ended(reason)`, `states` finished, inbox finished, later traffic and
    /// `start` ignored.
    public nonisolated func end(_ reason: BrowserMediaEndReason) { finish(.ended(reason)) }

    /// Ends the lane with `final` (unless already ended: the first end wins).
    nonisolated func finish(_ final: BrowserMediaLaneState) {
        let first = finished.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        inbox.finish()
        jobs.finish()
        liveGeneration.withLock { $0 = -1 }
        gapTask.withLock { task in
            task?.cancel()
            task = nil
        }
        guard first else { return }
        published.withLock { $0 = final }
        statesContinuation.yield(final)
        statesContinuation.finish()
    }

    private nonisolated var isFinished: Bool { finished.withLock { $0 } }
    private nonisolated func isLive(_ generation: Int) -> Bool { liveGeneration.withLock { $0 == generation } }

    /// Test seam: frames waiting for an earlier seq.
    var bufferedCount: Int { buffer.count }
    /// Test seam: a prepared still waiting for its page's frame.
    var hasReadyStill: Bool { readyStill != nil }

    private func receive(_ message: Inbox) async {
        guard !isFinished else { return }
        switch message {
        case .gapExpired(let token):
            guard token == gapToken, !buffer.isEmpty else { return }
            await dropAll()
        case .prepared(let still):
            guard still.id == lastStill else { return }
            readyStill = still
            showReadyStill()
        case .wire(let wire):
            switch wire {
            case let .config(codec, width, height, scale, orientation, configEpoch, sets):
                guard acceptsTraffic, configEpoch == epoch else { return }
                let config = SimulatorLaneConfig(codec: codec, pixelWidth: width, pixelHeight: height, displayScale: scale,
                                                 orientationDegrees: orientation, parameterSets: sets, epoch: configEpoch)
                self.config = config
                retire()
                failures = 0
                newest = nil
                assembly.reset()
                readyStill = nil
                lastStill += 1
                jobs.yield(.configure(config, again: false, generation: generation))
                setState(.streaming)
            case let .frame(seq, keyframe, ptsUs, payload, refresh, _, content):
                let frame = SimulatorEncodedFrame(seq: seq, keyframe: keyframe, ptsUs: ptsUs, payload: payload)
                await receiveFrame(Incoming(frame: frame, content: content), refresh: refresh)
                showReadyStill()
            case let .still(piece):
                await receiveStill(piece)
            case .stop:
                // The browser lane ends with the `browser.media.ended` envelope; a lane `stop` is a straggler of v1
                // simulator semantics: ignored.
                break
            case .start, .ack, .keyframeRequest, .stillAck:
                break
            }
        }
    }

    private var acceptsTraffic: Bool {
        if isFinished { return false }
        switch state {
        case .starting, .streaming: return true
        case .idle, .ended, .connectionLost, .superseded, .decoderFailed: return false
        }
    }

    /// Every piece of this epoch is acked at receipt (the daemon paces on it), used or not.
    private func receiveStill(_ piece: LaneStillChunk) async {
        guard acceptsTraffic, config != nil, piece.epoch == epoch else { return }
        if let whole = assembly.add(piece) {
            lastStill += 1
            readyStill = nil
            let id = lastStill, sink = sink, inbox = inbox
            // Off this actor and the decode task: frames go on while a big picture is decoded.
            Task {
                guard let image = await sink.prepareStill(BrowserStill(width: whole.width, height: whole.height, png: whole.png)) else { return }
                inbox.yield(.prepared(Still(id: id, content: whole.content, image: image)))
            }
        }
        await send(.stillAck(epoch: epoch, content: piece.content, index: piece.index))
    }

    /// Behind the frames already handed to the decoder. The page may have changed since the still was taken: then never.
    private func showReadyStill() {
        guard let still = readyStill, let content = newest?.content else { return }
        if content != still.content {
            // Content ids only grow within a config: an older page's still is of no use any more.
            if Int32(bitPattern: content &- still.content) > 0 { readyStill = nil }
            return
        }
        guard !needKey else { return }
        readyStill = nil
        jobs.yield(.show(still, generation: generation))
    }

    private func receiveFrame(_ incoming: Incoming, refresh: Bool) async {
        guard acceptsTraffic, config != nil else { return }
        let frame = incoming.frame
        if newest.map({ Int32(bitPattern: frame.seq &- $0.seq) > 0 }) ?? true { newest = (frame.seq, incoming.content) }
        // Receipt: every current-epoch frame acked before ordering or decoding, late ones too (a duplicate, a frame of
        // a hole already jumped): the daemon ignores duplicate/unknown acks and its rate control sees every arrival.
        await send(.ack(epoch: epoch, seq: frame.seq, receiptUs: receiptClock()))
        guard acceptsTraffic else { return }
        guard let expected else {
            if frame.keyframe {
                self.expected = frame.seq
                await feed(incoming)
                await drain()
            } else {
                await requestKeyframe()
            }
            return
        }
        let distance = Int32(bitPattern: frame.seq &- expected)
        if distance < 0 { return }  // filled meanwhile (another await ran)
        if distance == 0 {
            await feed(incoming)
            await drain()
            return
        }
        // Ahead of a hole. A keyframe (any time) or a refresh (decoder state intact) is a recovery point: jump to it.
        if frame.keyframe || (refresh && !needKey) {
            buffer = buffer.filter { Int32(bitPattern: $0.key &- frame.seq) > 0 }
            // The jumped hole's timer goes with it: frames still waiting behind a new hole get a full `maxGap`.
            cancelGap()
            self.expected = frame.seq
            await feed(incoming)
            await drain()
            return
        }
        buffer[frame.seq] = incoming
        if buffer.count > Self.maxBuffered {
            await dropAll()
        } else if gapTask.withLock({ $0 == nil }) {
            armGap()
        }
    }

    /// Hands `frame` (the expected one) to the decode task, or skips it while a keyframe is needed.
    private func feed(_ incoming: Incoming) async {
        let frame = incoming.frame
        expected = frame.seq &+ 1
        if needKey, !frame.keyframe {
            await requestKeyframe()
            return
        }
        if frame.keyframe { needKey = false }
        queuedDecodes += 1
        jobs.yield(.decode(frame, content: incoming.content, generation: generation))
        if queuedDecodes > Self.maxQueuedDecodes { await dropAll() }  // the decoder can't keep up
    }

    private func drain() async {
        var advanced = false
        while let next = expected, let incoming = buffer.removeValue(forKey: next) {
            advanced = true
            await feed(incoming)
            guard acceptsTraffic, expected != nil else { return }
        }
        if buffer.isEmpty {
            cancelGap()
        } else if advanced || gapTask.withLock({ $0 == nil }) {
            cancelGap()
            armGap()
        }
    }

    /// A hole that never healed, or too many frames waiting: drop everything, start again from the next keyframe.
    private func dropAll() async {
        retire()
        await requestKeyframe()
    }

    /// Forgets pending and queued frames (a new config, a drop): the next keyframe starts the stream again.
    private func retire() {
        buffer.removeAll()
        cancelGap()
        expected = nil
        needKey = true
        queuedDecodes = 0
        generation += 1
        let current = generation
        liveGeneration.withLock { if $0 >= 0 { $0 = current } }
    }

    private func requestKeyframe() async {
        let now = elapsed()
        if let last = lastKeyframeRequest, now - last < Self.keyframeInterval { return }
        lastKeyframeRequest = now
        await send(.keyframeRequest)
    }

    private func jobDone(_ outcome: Outcome, keyframe: Bool, generation jobGeneration: Int) async {
        guard jobGeneration == generation else { return }
        queuedDecodes = max(0, queuedDecodes - 1)
        guard acceptsTraffic else { return }
        switch outcome {
        case .skipped: return
        case .decoded:
            failures = 0
            rebuildsWithoutDecode = 0
        case .failed:
            failures += 1
            needKey = true
            if failures >= Self.failureLimit, let config {
                guard rebuildsWithoutDecode < Self.rebuildLimit else {
                    // Fresh decoders never decode this stream: give up (the daemon detaches on the stop).
                    await send(.stop(.normal))
                    finish(.decoderFailed)
                    return
                }
                // A fresh decoder for the same stream; frames still queued for the broken one are dropped.
                rebuildsWithoutDecode += 1
                failures = 0
                retire()
                jobs.yield(.configure(config, again: true, generation: generation))
            }
            await requestKeyframe()
        }
    }

    private func armGap() {
        gapToken += 1
        let token = gapToken
        let clock = clock
        let inbox = inbox
        let task = Task {
            do { try await clock.sleep(for: Self.maxGap) } catch { return }
            inbox.yield(.gapExpired(token))
        }
        gapTask.withLock { old in
            old?.cancel()
            old = isFinished ? nil : task
        }
        if isFinished { task.cancel() }
    }

    private func cancelGap() {
        gapToken += 1
        gapTask.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    private func setState(_ new: BrowserMediaLaneState) {
        guard new != state, !isFinished else { return }
        state = new
        published.withLock { $0 = new }
        statesContinuation.yield(new)
    }
}
