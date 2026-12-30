import Foundation

/// Per-viewer send policy of one browser media session (#317). Pure: time is `now`, the caller's clock reading; the
/// caller (`BrowserMedia`) performs the returned actions on the host media channel.
struct BrowserMediaSender: Sendable {
    struct Limits: Sendable, Equatable {
        var startBitrate = 4_000_000
        var minBitrate = 300_000
        var maxBitrate = 50_000_000
        /// Unacked bytes above `bitrate x holdWindow` hold the host encoder.
        var holdWindow: Duration = .milliseconds(100)
        /// Oldest unacked frame older than this (strictly): drop it and every later one.
        var abandonAfter: Duration = .milliseconds(400)
        /// Re-request a keyframe/refresh this often while recovering; viewer keyframe requests coalesce within it.
        var recoveryRetry: Duration = .milliseconds(300)
        /// Ack-latency floor = minimum over this window.
        var minLatencyWindow: Duration = .seconds(5)
        /// `rate` sent only when the bitrate moved more than this fraction from the last sent one.
        var rateChangeThreshold = 0.02
    }

    enum Need: Equatable, Sendable { case none, refresh, keyframe }

    enum Action: Equatable, Sendable {
        case hold(Bool)
        case rate(bitrate: Int)
        case keyframe
        case refresh
        /// Token + 1 values as the records carry them.
        case ltr([UInt64])
    }

    struct Outgoing: Equatable, Sendable {
        let seq: UInt32
        let record: HostMediaRecord
    }

    private struct Pending: Sendable {
        let n: UInt64
        let bytes: Int
        let sentAt: Duration
        let keyframe: Bool
        /// The same picture again, encoded over the bitrate by the host (a settled page's pass, #1521).
        let repeats: Bool
        /// Its latency tells the video's rate: nothing else was on the link ahead of it.
        let measures: Bool
    }

    private struct Sample: Sendable {
        let at: Duration
        let latency: Duration
        let bytes: Int
    }

    private struct Token: Sendable {
        let n: UInt64
        let token: UInt64
    }

    /// How the newest big frame got through: what the rate can't tell, as it climbs on small frames over any link.
    private struct Proof: Sendable {
        let bytes: Int
        /// nil = given up.
        let latency: Duration?
    }

    /// Under the host's still delay (`StillPacer::kStillDelay`): a page about to get its still is not moving.
    private static let movingWithin: Duration = .milliseconds(150)
    /// Window of deliveries the link-bandwidth estimate sums.
    private static let linkWindow: Duration = .seconds(1)

    let limits: Limits
    private(set) var bitrate: Int
    private(set) var need: Need = .keyframe
    private(set) var held = false
    private(set) var generation = 0
    /// 64-bit internal sequence; the wire seq is its low 32 bits (wraps), so ordering never breaks at the wrap.
    private var nextN: UInt64 = 0
    private var unacked: [Pending] = []
    private var ltrs: [Token] = []
    private var keyframeAcked = false
    private var lastRequest: Duration?
    private var samples: [Sample] = []
    private var lastTick: Duration?
    private var lastSentBitrate: Int
    private var lastContent: UInt32?
    /// Times frames were given up because the viewer didn't get them in time.
    private(set) var giveUps = 0
    /// When the last frame showing something new was admitted.
    private var lastChange: Duration?
    private var proof: Proof?

    init(limits: Limits = Limits(), bitrate start: Int? = nil) {
        self.limits = limits
        bitrate = min(limits.maxBitrate, max(limits.minBitrate, start ?? limits.startBitrate))
        lastSentBitrate = bitrate
    }

    var unackedBytes: Int { unacked.reduce(0) { $0 + $1.bytes } }
    var unackedCount: Int { unacked.count }
    private var holdBytes: Int { Int(Double(bitrate) / 8 * Self.seconds(limits.holdWindow)) }

    func isMoving(now: Duration) -> Bool { lastChange.map { now - $0 <= Self.movingWithin } ?? false }

    /// A full-colour keyframe (up to twice the bytes of the H.264 one seen) would arrive well before `abandonAfter`.
    var carriesFullColour: Bool {
        guard let latency = proof?.latency else { return false }
        let floor = min(latency, samples.map(\.latency).min() ?? .zero)
        return floor + (latency - floor) * 2 <= limits.abandonAfter * 3 / 4
    }

    mutating func setNextSequenceForTesting(_ n: UInt64) { nextN = n }

    /// A host record of `generation`: sent (with its seq) or dropped, plus actions for the host. `linkShared`: pieces of a still
    /// are on the way ahead of it.
    mutating func admit(_ record: HostMediaRecord, generation gen: Int, now: Duration, linkShared: Bool = false) -> (send: Outgoing?, actions: [Action]) {
        guard gen == generation else { return (nil, []) }
        switch need {
        case .keyframe where !record.isKeyframe: return (nil, [])
        case .refresh where !(record.isKeyframe || record.isRefresh): return (nil, [])
        default: break
        }
        need = .none
        let n = nextN
        nextN &+= 1
        if record.isKeyframe {
            ltrs.removeAll()
            keyframeAcked = false
        }
        if record.ltr != 0 { ltrs.append(Token(n: n, token: record.ltr)) }
        let repeats = record.content != nil && record.content == lastContent
        lastContent = record.content
        if !repeats { lastChange = now }
        let measures = !repeats && !linkShared && !unacked.contains(where: \.repeats)
        unacked.append(Pending(n: n, bytes: record.payload.count, sentAt: now, keyframe: record.isKeyframe, repeats: repeats, measures: measures))
        let actions = holdAction().map { [$0] } ?? []
        return (Outgoing(seq: UInt32(truncatingIfNeeded: n), record: record), actions)
    }

    /// The viewer received `seq` whole (lane ack). Unknown, duplicate and abandoned seqs change nothing.
    mutating func ack(seq: UInt32, now: Duration) -> [Action] {
        guard let index = unacked.firstIndex(where: { UInt32(truncatingIfNeeded: $0.n) == seq }) else { return [] }
        let done = unacked.remove(at: index)
        if done.keyframe { keyframeAcked = true }
        // A receipt before the send (clock skew, reordering) counts as zero latency, never a negative floor.
        if done.measures { samples.append(Sample(at: now, latency: max(.zero, now - done.sentAt), bytes: done.bytes)) }
        samples.removeAll { now - $0.at > limits.minLatencyWindow }
        if done.measures, done.keyframe || proof.map({ done.bytes * 2 >= $0.bytes }) ?? false {
            proof = Proof(bytes: done.bytes, latency: max(.zero, now - done.sentAt))
        }
        var actions: [Action] = []
        // Tokens of frames before the first unacked one: that frame and every earlier one reached the viewer.
        let boundary = unacked.first?.n ?? nextN
        let released = ltrs.filter { $0.n < boundary }.map(\.token)
        ltrs.removeAll { $0.n < boundary }
        if !released.isEmpty { actions.append(.ltr(released)) }
        if let hold = holdAction() { actions.append(hold) }
        return actions
    }

    /// Every 100 ms: abandon and recovery re-requests.
    mutating func pace(now: Duration) -> [Action] {
        if let oldest = unacked.first, now - oldest.sentAt > limits.abandonAfter {
            giveUps += 1
            var actions: [Action] = []
            let gap = oldest.n
            // An older keyframe's ack must not make a refresh stand in for a newer keyframe lost with the gap.
            let pendingKey = unacked.contains(where: \.keyframe)
            proof = Proof(bytes: unacked.map(\.bytes).max() ?? 0, latency: nil)
            unacked.removeAll()
            ltrs.removeAll { $0.n >= gap }
            bitrate = max(limits.minBitrate, Int((Double(bitrate) * 0.6).rounded()))
            if let rate = rateAction() { actions.append(rate) }
            // Release before the request so the host encodes the recovery frame.
            if held {
                held = false
                actions.append(.hold(false))
            }
            need = keyframeAcked && !pendingKey && need != .keyframe ? .refresh : .keyframe
            actions.append(need == .refresh ? .refresh : .keyframe)
            lastRequest = now
            return actions
        }
        guard need != .none else { return [] }
        // A need nobody asked for (start, encoder restart): arm the retry clock; the request follows one interval later.
        guard let last = lastRequest else {
            lastRequest = now
            return []
        }
        if now - last >= limits.recoveryRetry {
            lastRequest = now
            return [need == .refresh ? .refresh : .keyframe]
        }
        return []
    }

    /// Every 200 ms: rate control from the median queueing delay of the acks since the last tick.
    mutating func rateTick(now: Duration) -> [Action] {
        let since = lastTick
        lastTick = now
        let fresh = samples.filter { sample in since.map { sample.at > $0 } ?? true }
        guard !fresh.isEmpty, let floor = samples.map(\.latency).min() else { return [] }
        let link = Double(max(bitrate, deliveredBitsPerSecond(now: now)))
        let delays = fresh.map { Self.seconds($0.latency) - Self.seconds(floor) - Double($0.bytes * 8) / link }.sorted()
        let median = delays[delays.count / 2]
        let factor = median > 0.100 ? 0.8 : median > 0.050 ? 0.94 : median < 0.025 ? 1.08 : 1
        bitrate = min(limits.maxBitrate, max(limits.minBitrate, Int((Double(bitrate) * factor).rounded())))
        // A new rate moves the hold budget: re-evaluate against the unacked bytes.
        return [rateAction(), holdAction()].compactMap { $0 }
    }

    /// The caller dropped a frame because too much already waits for this viewer.
    mutating func overflowed(now: Duration) -> [Action] {
        giveUps += 1
        return keyframeRequested(now: now)
    }

    /// The viewer asked for a keyframe (lane keyframeRequest; the client rate-limits, this coalesces per recoveryRetry).
    mutating func keyframeRequested(now: Duration) -> [Action] {
        ltrs.removeAll()
        if need == .keyframe, let last = lastRequest, now - last < limits.recoveryRetry { return [] }
        need = .keyframe
        lastRequest = now
        return [.keyframe]
    }

    /// Admitted frames the caller could not deliver (an oversize/malformed keyframe and the deltas queued behind it): no
    /// longer unacked (no phantom bytes holding the encoder or aging into an abandon), their LTR tokens never released;
    /// a keyframe is asked unless `keyframeQueued` (a later keyframe already waits in the caller's queue).
    mutating func discard(seqs: [UInt32], keyframeQueued: Bool, now: Duration) -> [Action] {
        let gone = Set(seqs)
        let dropped = Set(unacked.filter { gone.contains(UInt32(truncatingIfNeeded: $0.n)) }.map(\.n))
        unacked.removeAll { dropped.contains($0.n) }
        ltrs.removeAll { dropped.contains($0.n) }
        var actions: [Action] = []
        // Release before the request so the host encodes the recovery frame.
        if let hold = holdAction() { actions.append(hold) }
        if !keyframeQueued { actions += keyframeRequested(now: now) }
        return actions
    }

    /// A new host encoder (new sid): generation + 1, need keyframe, nothing unacked, LTRs forgotten, hold cleared.
    /// Seqs keep counting, so acks of the old encoder's frames never match.
    mutating func encoderRestarted() {
        generation += 1
        need = .keyframe
        held = false
        unacked.removeAll()
        ltrs.removeAll()
        keyframeAcked = false
        lastContent = nil
        lastRequest = nil
    }

    /// `hold(true)` once unacked bytes exceed the budget, `hold(false)` once back within it; nil when unchanged.
    private mutating func holdAction() -> Action? {
        let over = unackedBytes > holdBytes
        guard over != held else { return nil }
        held = over
        return .hold(over)
    }

    private mutating func rateAction() -> Action? {
        let change = abs(Double(bitrate - lastSentBitrate)) / Double(lastSentBitrate)
        guard change > limits.rateChangeThreshold else { return nil }
        lastSentBitrate = bitrate
        return .rate(bitrate: bitrate)
    }

    private func deliveredBitsPerSecond(now: Duration) -> Int {
        samples.filter { now - $0.at <= Self.linkWindow }.reduce(0) { $0 + $1.bytes * 8 }
    }

    private static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
