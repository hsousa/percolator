import Foundation
import os
import PercolatorProtocol

/// The video lane of one attached simulator (#289): encodes the worker's frame ring for the connections that sent a
/// lane `start` (one subscriber per connection). Subscribers with equal `(codecPrefs, maxLongSide)` share one encoder
/// and one encode per tick (at most `maxEncoders` groups). One pump task polls the ring while anyone subscribes:
/// latest frame wins, nothing is queued; a subscriber gets a frame only with credit (`unacked < window`) and no send
/// in flight. A subscriber that misses a frame of its group (no credit, still sending) needs a keyframe next, so its
/// decoder never sees a frame whose reference it lacks. A watchdog task (while anyone subscribes) recovers a stalled
/// ring: keyframe + `config`, then an encoder rebuild, then one ring remap, then quiet until the ring moves.
actor VideoEncodeLane {
    struct GroupKey: Hashable, Sendable {
        let codecPrefs: [SimulatorCodec]
        let maxLongSide: UInt16
    }

    private struct Subscriber {
        let streamID: UInt32
        /// The client's lane epoch (from its `start`), echoed in every `config`.
        let epoch: UInt32
        let key: GroupKey
        let send: LaneSend
        /// Frames sent / acked so far; the wire `seq` is `sent` truncated to 32 bits.
        var sent: UInt64 = 0
        var acked: UInt64 = 0
        /// Token of the send in flight (one at a time).
        var inFlight: Int?
        var needsKeyframe = true
        /// The group `configVersion` this subscriber last got a `config` for (-1: none yet).
        var configVersion = -1
        /// When its last `keyframeRequest` was honoured (`keyframeRequestClock`); nil = none yet.
        var lastKeyframeRequest: Duration?
        var unacked: Int { Int(sent - acked) }
    }

    private struct PendingStart {
        var message: SimulatorLaneMessage
        var streamID: UInt32
        var send: LaneSend
        let token: Int
        let timer: Task<Void, Never>
    }

    private struct Group {
        let id: Int
        let encoder: any FrameEncoding
        var config: EncoderConfig?
        var configVersion = 0
        var sourceWidth = 0
        var sourceHeight = 0
        var orientationDegrees = 0
        var lastCounter: UInt64?
        var pendingKeyframe = false
        /// Consecutive encode failures: the first re-requests a keyframe, the second ends the group (`stalled`).
        var failures = 0
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulator-lane")

    let udid: String
    private let ring: any RingSource
    private let makeEncoder: FrameEncoderFactory
    private let clock: LaneClock
    /// Times the start rate limit (held-start timers too); the pump and sends use `clock`.
    private let startClock: LaneClock
    private let window: Int
    private let stallTimeout: Duration
    private let maxEncoders: Int
    private let startInterval: Duration
    private let tick: Duration
    /// The watchdog acts only while this says the device is booted.
    private let isBooted: @Sendable () async -> Bool
    private let watchdogClock: LaneClock
    private let watchdogInterval: Duration
    /// Coalesces `keyframeRequest`: at most one honoured per subscriber per `keyframeRequestInterval`.
    private let keyframeRequestClock: LaneClock
    private let keyframeRequestInterval: Duration

    private var subscribers: [UUID: Subscriber] = [:]
    private var groups: [GroupKey: Group] = [:]
    private var lastStart: [UUID: Duration] = [:]
    /// The newest `start` a connection sent inside `startInterval`: applied when the interval elapses (a newer one
    /// replaces it; `stop`, connection end and detach cancel it).
    private var pendingStarts: [UUID: PendingStart] = [:]
    private var pump: Task<Void, Never>?
    private var pumpID = 0
    private var nextGroupID = 0
    private var nextSendToken = 0
    private var closed = false
    private var watchdog: Task<Void, Never>?
    /// Bumped whenever the watchdog stops: an older task's check, resuming from an await, does nothing.
    private var watchdogID = 0
    /// The ring counter the current stall is measured from (nil: none yet, e.g. not booted) and the stages it reached.
    private var stallCounter: UInt64?
    private var stallStage = 0
    /// Watchdog checks finished (test seam).
    private(set) var watchdogChecks = 0
    /// Encoded frames over `SimulatorWire.maxFramePayload`, dropped (test seam, logged).
    private(set) var oversizeDrops = 0

    init(udid: String, ring: any RingSource, makeEncoder: @escaping FrameEncoderFactory, clock: any Clock<Duration> = ContinuousClock(),
         window: Int = 2, stallTimeout: Duration = .seconds(5), maxEncoders: Int = 4, startInterval: Duration = .seconds(1),
         tick: Duration = .milliseconds(8), isBooted: @escaping @Sendable () async -> Bool = { true },
         watchdogClock: (any Clock<Duration>)? = nil, watchdogInterval: Duration = .seconds(3),
         startClock: (any Clock<Duration>)? = nil, keyframeRequestClock: (any Clock<Duration>)? = nil,
         keyframeRequestInterval: Duration = .milliseconds(250)) {
        self.udid = udid
        self.ring = ring
        self.makeEncoder = makeEncoder
        self.clock = LaneClock(clock)
        self.startClock = startClock.map { LaneClock($0) } ?? LaneClock(clock)
        self.window = max(1, window)
        self.stallTimeout = stallTimeout
        self.maxEncoders = maxEncoders
        self.startInterval = startInterval
        self.tick = tick
        self.isBooted = isBooted
        self.watchdogClock = watchdogClock.map { LaneClock($0) } ?? LaneClock(clock)
        self.watchdogInterval = watchdogInterval
        self.keyframeRequestClock = keyframeRequestClock.map { LaneClock($0) } ?? LaneClock(clock)
        self.keyframeRequestInterval = keyframeRequestInterval
    }

    var subscriberCount: Int { subscribers.count }
    var encoderCount: Int { groups.count }
    var isPumping: Bool { pump != nil }
    var isWatchdogRunning: Bool { watchdog != nil }
    /// Frames sent and not yet acked by `connection`'s subscriber; nil when it has none (test seam).
    func unacked(_ connection: UUID) -> Int? { subscribers[connection]?.unacked }
    /// Whether `connection`'s subscriber has a send in flight (test seam).
    func isSending(_ connection: UUID) -> Bool { subscribers[connection]?.inFlight != nil }

    /// A lane `start` from `connection` on `streamID`. A start within `startInterval` of the last accepted one is held:
    /// only the newest held start per connection is kept, applied once the interval elapses. An unknown version or no
    /// codec → `stop(.unsupported)`; a new group past `maxEncoders` likewise. A start from a connection already
    /// subscribed supersedes its subscription (fresh `config` + keyframe, `seq` from 0; no `stop` to itself). A
    /// supersede refused by the cap ends the old subscription too (its group released when unused): one
    /// `stop(.unsupported)`, nothing left subscribed.
    func start(connection: UUID, message: SimulatorLaneMessage, streamID: UInt32, send: @escaping LaneSend) async {
        guard case .start = message else { return }
        guard !closed else {
            LaneDelivery.stop(.detached, streamID: streamID, via: send)
            return
        }
        let now = startClock.elapsed()
        if let last = lastStart[connection], now - last < startInterval {
            hold(connection: connection, message: message, streamID: streamID, send: send, due: startInterval - (now - last))
            return
        }
        pendingStarts.removeValue(forKey: connection)?.timer.cancel()
        lastStart[connection] = now
        await apply(connection: connection, message: message, streamID: streamID, send: send)
    }

    /// Keeps `message` as `connection`'s held start (replacing an older held one, whose timer keeps running).
    private func hold(connection: UUID, message: SimulatorLaneMessage, streamID: UInt32, send: @escaping LaneSend, due: Duration) {
        if pendingStarts[connection] != nil {
            pendingStarts[connection]?.message = message
            pendingStarts[connection]?.streamID = streamID
            pendingStarts[connection]?.send = send
            return
        }
        let clock = startClock
        nextSendToken += 1
        let token = nextSendToken
        let timer = Task { [weak self] in
            do { try await clock.sleep(due) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.applyHeld(connection, token: token)
        }
        pendingStarts[connection] = PendingStart(message: message, streamID: streamID, send: send, token: token, timer: timer)
    }

    /// `token` tells this timer's held start from a later one (a cancelled timer may already be past its sleep).
    private func applyHeld(_ connection: UUID, token: Int) async {
        guard !closed, pendingStarts[connection]?.token == token, let held = pendingStarts.removeValue(forKey: connection) else { return }
        lastStart[connection] = startClock.elapsed()
        await apply(connection: connection, message: held.message, streamID: held.streamID, send: held.send)
    }

    private func apply(connection: UUID, message: SimulatorLaneMessage, streamID: UInt32, send: @escaping LaneSend) async {
        guard case let .start(version, epoch, maxLongSide, codecPrefs, _) = message else { return }
        guard version == SimulatorLaneMessage.laneVersion, !codecPrefs.isEmpty else {
            LaneDelivery.stop(.unsupported, streamID: streamID, via: send)
            return
        }
        let key = GroupKey(codecPrefs: codecPrefs, maxLongSide: maxLongSide)
        let previous = subscribers.removeValue(forKey: connection)
        if let previous, previous.key != key { await releaseGroupIfUnused(previous.key) }
        guard !closed else { return }
        if groups[key] == nil {
            guard groups.count < maxEncoders else {
                if subscribers.isEmpty { stopWatchdog() }
                LaneDelivery.stop(.unsupported, streamID: streamID, via: send)
                return
            }
            nextGroupID += 1
            groups[key] = Group(id: nextGroupID, encoder: makeEncoder())
        }
        // A superseded send still in flight keeps the slot: the new stream's first frame never overtakes it.
        subscribers[connection] = Subscriber(streamID: streamID, epoch: epoch, key: key, send: send, inFlight: previous?.inFlight)
        startPumpIfNeeded()
        startWatchdogIfNeeded()
    }

    /// `ack`, `keyframeRequest` or `stop` from `connection`; anything else (or no subscription) is ignored.
    func receive(connection: UUID, _ message: SimulatorLaneMessage) async {
        if case .stop = message { pendingStarts.removeValue(forKey: connection)?.timer.cancel() }
        guard var subscriber = subscribers[connection] else { return }
        switch message {
        case let .ack(epoch, seq, _):
            // An ack of an older stream (superseded start) never credits this one.
            guard epoch == subscriber.epoch else { return }
            // Only an outstanding seq counts: unknown or already acked ones change nothing (unacked never negative).
            var index = subscriber.acked
            while index < subscriber.sent {
                if UInt32(truncatingIfNeeded: index) == seq {
                    subscriber.acked = index + 1
                    break
                }
                index += 1
            }
            subscribers[connection] = subscriber
        case .keyframeRequest:
            // A decoder failing every frame asks each time: one keyframe per interval is enough.
            let now = keyframeRequestClock.elapsed()
            if let last = subscriber.lastKeyframeRequest, now - last < keyframeRequestInterval { return }
            subscriber.lastKeyframeRequest = now
            subscriber.needsKeyframe = true
            subscribers[connection] = subscriber
        case .stop:
            await remove(connection)
        default:
            break
        }
    }

    /// The connection is gone: its rate-limit stamp goes too.
    func connectionEnded(_ connection: UUID) async {
        lastStart[connection] = nil
        await unsubscribe(connection)
    }

    /// The connection left the session's topic: its subscription and held start end, but its start rate limit stays
    /// (an `unsub`/`sub`/`start` cycle never bypasses it).
    func unsubscribe(_ connection: UUID) async {
        pendingStarts.removeValue(forKey: connection)?.timer.cancel()
        await remove(connection)
    }

    /// The device went away: every subscriber gets `stop(.detached)`, every encoder stops, the ring is unmapped. Later
    /// starts are answered `stop(.detached)`. The pump is cancelled and awaited first, so no `encode` runs during `stop`.
    func detach() async {
        closed = true
        // Not awaited: it may sit in `isBooted` (a `simctl list`); every check re-checks `closed` after each await.
        stopWatchdog()
        for (connection, held) in pendingStarts {
            held.timer.cancel()
            // Answered unless its connection's subscription on that stream gets its own `stop` below.
            if subscribers[connection]?.streamID != held.streamID {
                LaneDelivery.stop(.detached, streamID: held.streamID, via: held.send)
            }
        }
        pendingStarts.removeAll()
        if let running = pump {
            running.cancel()
            await running.value
        }
        pump = nil
        for subscriber in subscribers.values { LaneDelivery.stop(.detached, streamID: subscriber.streamID, via: subscriber.send) }
        subscribers.removeAll()
        lastStart.removeAll()
        let stopping = groups.values.map(\.encoder)
        groups.removeAll()
        for encoder in stopping { await encoder.stop() }
        ring.close()
    }

    // MARK: - Subscribers and groups

    private func remove(_ connection: UUID) async {
        guard let subscriber = subscribers.removeValue(forKey: connection) else { return }
        if subscribers.isEmpty { stopWatchdog() }
        await releaseGroupIfUnused(subscriber.key)
    }

    /// Stops and forgets `key`'s encoder once no subscriber uses it.
    private func releaseGroupIfUnused(_ key: GroupKey) async {
        guard !subscribers.values.contains(where: { $0.key == key }), let group = groups.removeValue(forKey: key) else { return }
        await group.encoder.stop()
    }

    /// Ends every subscriber of `key` with `reason` and stops its encoder.
    private func endGroup(_ key: GroupKey, _ reason: SimulatorLaneStopReason) async {
        for (connection, subscriber) in subscribers where subscriber.key == key {
            subscribers[connection] = nil
            LaneDelivery.stop(reason, streamID: subscriber.streamID, via: subscriber.send)
        }
        if subscribers.isEmpty { stopWatchdog() }
        if let group = groups.removeValue(forKey: key) { await group.encoder.stop() }
    }

    // MARK: - Pump

    private func startPumpIfNeeded() {
        guard pump == nil, !closed else { return }
        pumpID += 1
        let id = pumpID
        pump = Task { await self.runPump(id) }
    }

    private func runPump(_ id: Int) async {
        while !Task.isCancelled, !closed, !subscribers.isEmpty {
            await pumpOnce()
            try? await clock.sleep(tick)
        }
        // Checked and cleared without a suspension in between: a `start` either saw this pump or starts a new one.
        if pumpID == id { pump = nil }
    }

    private func pumpOnce() async {
        if await ring.refresh() {
            // A new ring (resize, restart): every group reconfigures, so every subscriber gets a `config` and a keyframe.
            for key in groups.keys { groups[key]?.config = nil }
        }
        let counter = ring.frameCounter
        for key in Array(groups.keys) { await serve(key, counter: counter) }
    }

    /// Subscribers of `key` that may get a frame now.
    private func ready(_ key: GroupKey) -> [UUID] {
        subscribers.filter { $0.value.key == key && $0.value.inFlight == nil && $0.value.unacked < window }.map(\.key)
    }

    /// One encode for `key` when a ready subscriber wants it (new frame, keyframe needed, config pending).
    private func serve(_ key: GroupKey, counter: UInt64) async {
        guard let group = groups[key] else { return }
        let members = ready(key)
        guard !members.isEmpty else { return }
        let wantsKeyframe = group.pendingKeyframe || group.config == nil || members.contains { connection in
            guard let subscriber = subscribers[connection] else { return false }
            return subscriber.needsKeyframe || subscriber.configVersion != group.configVersion
        }
        guard wantsKeyframe || group.lastCounter != counter, let snapshot = ring.latest() else { return }
        let header = snapshot.header
        var force = wantsKeyframe
        if group.config == nil || group.sourceWidth != header.width || group.sourceHeight != header.height {
            guard await configure(key, group: group, header: header) else { return }
            force = true
        } else if group.orientationDegrees != header.orientationDegrees {
            groups[key]?.orientationDegrees = header.orientationDegrees
            groups[key]?.configVersion += 1
            force = true
        }
        let ptsUs = Self.microseconds(clock.elapsed())
        let encoded: EncodedFrame?
        do {
            encoded = try await group.encoder.encode(snapshot.pixels, width: header.width, height: header.height,
                                                     bytesPerRow: header.bytesPerRow, ptsUs: ptsUs, forceKeyframe: force)
        } catch {
            guard !closed, groups[key]?.id == group.id else { return }
            groups[key]?.failures += 1
            Self.logger.error("encode failed for \(self.udid, privacy: .public): \(String(describing: error), privacy: .public)")
            if (groups[key]?.failures ?? 0) >= 2 { await endGroup(key, .stalled) } else { groups[key]?.pendingKeyframe = true }
            return
        }
        guard !closed, groups[key]?.id == group.id else { return }
        groups[key]?.failures = 0
        groups[key]?.lastCounter = header.frameCounter
        guard let encoded else {
            groups[key]?.pendingKeyframe = force
            return
        }
        guard encoded.payload.count <= SimulatorWire.maxFramePayload else {
            oversizeDrops += 1
            groups[key]?.pendingKeyframe = true
            Self.logger.error("dropped an oversize frame (\(encoded.payload.count) bytes) for \(self.udid, privacy: .public)")
            return
        }
        groups[key]?.pendingKeyframe = force && !encoded.keyframe
        deliver(encoded, ptsUs: ptsUs, key: key)
    }

    /// (Re)configures `group`'s encoder for `header`'s size; false (group ended `unsupported`, or replaced) on failure.
    private func configure(_ key: GroupKey, group: Group, header: FrameRing.Header) async -> Bool {
        let target = Self.targetSize(width: header.width, height: header.height, maxLongSide: key.maxLongSide)
        let config: EncoderConfig
        do {
            config = try await group.encoder.configure(codecPrefs: key.codecPrefs, width: target.width, height: target.height)
        } catch {
            guard groups[key]?.id == group.id else { return false }
            Self.logger.error("no encoder for \(self.udid, privacy: .public): \(String(describing: error), privacy: .public)")
            await endGroup(key, .unsupported)
            return false
        }
        guard groups[key]?.id == group.id else { return false }
        // The lane `config` encoding traps past these bounds: refuse the encoder instead.
        guard config.parameterSets.count <= 255, config.parameterSets.allSatisfy({ $0.count <= Int(UInt16.max) }) else {
            await endGroup(key, .unsupported)
            return false
        }
        groups[key]?.config = config
        groups[key]?.configVersion += 1
        groups[key]?.sourceWidth = header.width
        groups[key]?.sourceHeight = header.height
        groups[key]?.orientationDegrees = header.orientationDegrees
        return true
    }

    /// Hands `frame` to every ready subscriber of `key` (preceded by a `config` when theirs is stale); the others
    /// missed it and need a keyframe.
    private func deliver(_ frame: EncodedFrame, ptsUs: UInt64, key: GroupKey) {
        guard let group = groups[key], let config = group.config else { return }
        for (connection, var subscriber) in subscribers where subscriber.key == key {
            let staleConfig = subscriber.configVersion != group.configVersion
            guard subscriber.inFlight == nil, subscriber.unacked < window, frame.keyframe || !(subscriber.needsKeyframe || staleConfig) else {
                // Its own flag asks for the keyframe once it is ready again; the others aren't forced meanwhile.
                subscribers[connection]?.needsKeyframe = true
                continue
            }
            var messages: [SimulatorLaneMessage] = []
            if staleConfig {
                messages.append(.config(
                    codec: config.codec, pixelWidth: UInt16(clamping: config.pixelWidth), pixelHeight: UInt16(clamping: config.pixelHeight),
                    displayScale: group.sourceWidth > 0 ? Float(config.pixelWidth) / Float(group.sourceWidth) : 1,
                    orientationDegrees: UInt16(clamping: group.orientationDegrees), epoch: subscriber.epoch,
                    parameterSets: config.parameterSets))
                subscriber.configVersion = group.configVersion
            }
            messages.append(.frame(seq: UInt32(truncatingIfNeeded: subscriber.sent), keyframe: frame.keyframe, ptsUs: ptsUs,
                                   payload: frame.payload))
            subscriber.sent += 1
            if frame.keyframe { subscriber.needsKeyframe = false }
            nextSendToken += 1
            subscriber.inFlight = nextSendToken
            subscribers[connection] = subscriber
            dispatch(messages.map { $0.frame(streamID: subscriber.streamID) }, to: connection, token: nextSendToken, via: subscriber.send)
        }
    }

    private func dispatch(_ frames: [Frame], to connection: UUID, token: Int, via send: @escaping LaneSend) {
        let clock = clock
        let timeout = stallTimeout
        Task { [weak self] in
            let outcome = await LaneDelivery.send(frames, via: send, within: timeout, clock: clock)
            await self?.sendFinished(connection, token: token, outcome)
        }
    }

    private func sendFinished(_ connection: UUID, token: Int, _ outcome: LaneSendOutcome) async {
        guard subscribers[connection]?.inFlight == token else { return }
        switch outcome {
        case .sent:
            subscribers[connection]?.inFlight = nil
        case .stalled:
            Self.logger.error("a lane send stalled for \(self.udid, privacy: .public): subscriber dropped")
            // Best effort: queued behind the stuck send, it reaches the client once the link drains (`stopped(.stalled)`
            // there instead of a frozen picture).
            if let subscriber = subscribers[connection] {
                LaneDelivery.stop(.stalled, streamID: subscriber.streamID, via: subscriber.send)
            }
            await remove(connection)
        case .failed:
            await remove(connection)
        }
    }

    // MARK: - Watchdog

    private func startWatchdogIfNeeded() {
        guard watchdog == nil, !closed else { return }
        watchdogID += 1
        let id = watchdogID
        stallCounter = ring.frameCounter
        stallStage = 0
        let clock = watchdogClock
        let interval = watchdogInterval
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(interval) } catch { return }
                guard let self, await self.watchdogCheck(id) else { return }
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        watchdogID += 1
    }

    private func watchdogCurrent(_ id: Int) -> Bool { watchdogID == id && !closed && !Task.isCancelled }

    /// One interval elapsed: progress (or not booted) resets; unchanged → the next stage. False = this watchdog is over.
    private func watchdogCheck(_ id: Int) async -> Bool {
        guard watchdogCurrent(id) else { return false }
        defer { watchdogChecks += 1 }
        let booted = await isBooted()
        guard watchdogCurrent(id) else { return false }
        if booted, await ring.followRecorded() {
            // The service recorded another ring than the mapped (a re-attach after the watchdog went quiet): the lane
            // follows it; counting starts over on it.
            guard watchdogCurrent(id) else { return false }
            for key in groups.keys { groups[key]?.config = nil }
            stallCounter = ring.frameCounter
            stallStage = 0
            return true
        }
        guard watchdogCurrent(id) else { return false }
        let counter = ring.frameCounter
        guard booted, counter == stallCounter else {
            // Progress (heartbeats included) or a baseline after not booted: counting starts over from here.
            stallCounter = booted ? counter : nil
            stallStage = 0
            return true
        }
        stallStage += 1
        switch stallStage {
        case 1:
            forceKeyframes()
        case 2:
            // A dead worker's ring never moves again: an encoder rebuild against it is pointless.
            guard await ring.workerRunning(), watchdogCurrent(id) else { return watchdogCurrent(id) }
            await rebuildEncoders()
        case 3:
            let remapped = await ring.remap()
            guard watchdogCurrent(id) else { return false }
            if remapped { for key in groups.keys { groups[key]?.config = nil } }
            // Quiet from here until the (possibly new) ring moves.
            stallCounter = ring.frameCounter
        default:
            break
        }
        return true
    }

    /// Stage 1: every subscriber's `config` turns stale, so the next encode is a forced keyframe after a `config`.
    private func forceKeyframes() {
        for key in groups.keys {
            groups[key]?.configVersion += 1
            groups[key]?.pendingKeyframe = true
        }
    }

    /// Stage 2: every group gets a fresh encoder (configured by the pump: `config` + keyframe to every subscriber; a
    /// configure failure ends the group `unsupported`). The config version carries over, so every subscriber's turns
    /// stale. Swapped before any await; the old encoders are stopped after (an `encode` may still run on one).
    private func rebuildEncoders() async {
        var retired: [any FrameEncoding] = []
        for (key, old) in groups {
            nextGroupID += 1
            var fresh = Group(id: nextGroupID, encoder: makeEncoder())
            fresh.configVersion = old.configVersion
            groups[key] = fresh
            retired.append(old.encoder)
        }
        for encoder in retired { await encoder.stop() }
    }

    // MARK: - Helpers

    /// The encoded size for a `width`×`height` ring: scaled so the long side is at most `maxLongSide` (0 = native),
    /// aspect kept, each side even (≥ 2).
    static func targetSize(width: Int, height: Int, maxLongSide: UInt16) -> (width: Int, height: Int) {
        var scaledWidth = width
        var scaledHeight = height
        let long = max(width, height)
        if maxLongSide > 0, long > Int(maxLongSide) {
            let scale = Double(maxLongSide) / Double(long)
            scaledWidth = Int((Double(width) * scale).rounded())
            scaledHeight = Int((Double(height) * scale).rounded())
        }
        return (max(2, scaledWidth & ~1), max(2, scaledHeight & ~1))
    }

    private static func microseconds(_ duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        return UInt64(max(0, seconds)) * 1_000_000 + UInt64(max(0, attoseconds) / 1_000_000_000_000)
    }
}
