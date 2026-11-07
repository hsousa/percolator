import Darwin
import Foundation

/// The pump's time seam: monotonic `now` and `sleep` (tests drive virtual time).
public struct RingPacing: Sendable {
    public var now: @Sendable () -> Duration
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(now: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.now = now
        self.sleep = sleep
    }

    public static var live: RingPacing {
        let clock = ContinuousClock(), origin = clock.now
        return RingPacing(now: { clock.now - origin }, sleep: { try await Task.sleep(for: $0) })
    }
}

/// How `ringStart` names, paces and registers its rings. `.live`: `FrameRingWriter.makeName(pid: getpid())`,
/// `ContinuousClock`, `RingRegistry.shared` (unlinked by `WorkerExit`).
public struct RingFactory: Sendable {
    public var makeName: @Sendable () -> String
    public var pacing: RingPacing
    public var registry: RingRegistry

    public init(makeName: @escaping @Sendable () -> String, pacing: RingPacing = .live, registry: RingRegistry = .shared) {
        self.makeName = makeName
        self.pacing = pacing
        self.registry = registry
    }

    public static var live: RingFactory { RingFactory(makeName: { FrameRingWriter.makeName(pid: getpid()) }) }

    func make(for frame: Frame, epoch: UInt32) throws -> FrameRingWriter {
        try FrameRingWriter(name: makeName(), width: frame.width, height: frame.height, bytesPerRow: frame.bytesPerRow,
                            orientationDegrees: 0, epoch: epoch, registry: registry)
    }
}

enum RingOp {
    static let firstFrameTimeout: Duration = .seconds(5)
    /// A `nextFrame` timing out after this is a heartbeat (1 Hz on a quiet source).
    static let frameTimeout: Duration = .seconds(1)
    /// 60 fps cap: samples start at least this far apart (1/60 s rounded up: never more than 60 per second).
    static let minInterval: Duration = .nanoseconds(16_666_667)
    /// Sampling interval once nothing changed for `idleAfter` (20 Hz); back to `minInterval` at the first change.
    static let idleInterval: Duration = .milliseconds(50)
    static let idleAfter: Duration = .seconds(1)
    /// Damage-driven pacing: captures start at least this far apart (125/s ceiling). Below the 16.7 ms a 60 Hz guest
    /// needs, so each guest frame is captured the moment it is drawn; it only bounds the cost of a damage flood.
    static let damageSpacing: Duration = .milliseconds(8)
    /// While the screen is unchanged: `frameCounter += 1` at most this often.
    static let heartbeatInterval: Duration = .seconds(1)
    static let busyBackoff: Duration = .milliseconds(50)
    /// Device gone / not booted: retry this often (no heartbeat meanwhile).
    static let unavailableBackoff: Duration = .seconds(1)
    static let maxLongSideRange = 64...8192

    /// nil = absent (native size); `.failure` = invalid.
    static func maxLongSide(_ args: [String: String]) -> Result<Int?, RingArgumentError> {
        guard let text = args["maxLongSide"] else { return .success(nil) }
        guard let value = Int(text), maxLongSideRange.contains(value) else { return .failure(RingArgumentError()) }
        return .success(value)
    }
}

struct RingArgumentError: Error {}

/// The pump's clock bookkeeping (pure, times from `RingPacing.now`): when to sample next, when a heartbeat is due.
struct RingSchedule: Equatable {
    /// When the latest sample was DUE (its slot on the deadline grid), not when it actually started: wake lateness and
    /// capture time must not accumulate into the period.
    var lastSample: Duration
    var lastChange: Duration
    var lastBeat: Duration

    init(now: Duration) {
        lastSample = now
        lastChange = now
        lastBeat = now
    }

    func interval(now: Duration) -> Duration {
        now - lastChange >= RingOp.idleAfter ? RingOp.idleInterval : RingOp.minInterval
    }

    /// Claims the next sample slot: its deadline is the previous deadline + interval (deadline pacing). Returns how
    /// long to wait for it (≤ 0 = sample now). Behind by more than half an interval (slow capture, backoff, stall):
    /// the slot moves to `now` and the grid restarts there, so no catch-up burst follows (consecutive samples stay
    /// ≥ half an interval apart; on average never faster than the cap).
    mutating func nextWait(now: Duration) -> Duration {
        let step = interval(now: now)
        var due = lastSample + step
        if now - due > step / 2 { due = now }
        lastSample = due
        return due - now
    }

    /// A new frame was published.
    mutating func changed(now: Duration) {
        lastChange = now
        lastBeat = now
    }

    /// An unchanged sample: true (and the beat recorded) when the last publish/beat is ≥ `heartbeatInterval` ago.
    mutating func heartbeatDue(now: Duration) -> Bool {
        guard now - lastBeat >= RingOp.heartbeatInterval else { return false }
        lastBeat = now
        return true
    }
}

/// Nearest-neighbour downscale to fit `maxLongSide` (aspect kept, each side ≥ 1); frames already within it pass
/// through untouched. Output is tight BGRA in `buffer` (reused across frames).
enum FrameScaler {
    static func fit(_ frame: Frame, maxLongSide: Int?, buffer: inout Data) -> Frame {
        let long = max(frame.width, frame.height)
        guard let maxLongSide, long > maxLongSide else { return frame }
        let width = max(1, (frame.width * maxLongSide + long / 2) / long)
        let height = max(1, (frame.height * maxLongSide + long / 2) / long)
        let rowBytes = width * FramePacker.bytesPerPixel
        if buffer.count != rowBytes * height { buffer.count = rowBytes * height }
        let sourceStride = frame.bytesPerRow, sourceWidth = frame.width, sourceHeight = frame.height
        frame.pixels.withUnsafeBytes { source in
            buffer.withUnsafeMutableBytes { output in
                guard let from = source.baseAddress, let to = output.baseAddress else { return }
                for row in 0..<height {
                    let sourceRow = from + (row * sourceHeight / height) * sourceStride
                    let outputRow = to + row * rowBytes
                    for column in 0..<width {
                        let pixel = sourceRow.loadUnaligned(fromByteOffset: (column * sourceWidth / width) * 4, as: UInt32.self)
                        outputRow.storeBytes(of: pixel, toByteOffset: column * 4, as: UInt32.self)
                    }
                }
            }
        }
        return Frame(width: width, height: height, bytesPerRow: rowBytes, pixels: buffer)
    }
}

/// The one running ring of this worker (it drives one device) and its pump.
private actor RingController {
    private struct Running {
        var udid: String
        var maxLongSide: Int?
        var writer: FrameRingWriter
        var pump: Task<Void, Never>
        var generation: Int
        var stats: RingStatsBox
    }

    private let provider: any FrameSourceProvider
    private let factory: RingFactory
    private var running: Running?
    private var epoch: UInt32 = 0
    private var generation = 0

    init(provider: any FrameSourceProvider, factory: RingFactory) {
        self.provider = provider
        self.factory = factory
    }

    func start(udid: String, maxLongSide: Int?, developerDir: String) async throws -> [String: String] {
        if let running, running.udid == udid {
            // Absent = whatever the running ring uses; a different value would need a new ring the caller did not
            // ask to replace the old one with.
            if let maxLongSide, maxLongSide != running.maxLongSide { throw RingStartError.maxLongSideMismatch }
            return Self.result(running.writer)
        }
        stop()
        // Its own source (own `FrameCaptureQueue`), never the `frame` op's: the pump must not take that op's two
        // capture slots.
        let source = try await provider.makeSource(udid: udid, developerDir: developerDir)
        // The pump consumes damage: opt in before the first capture, which registers it.
        source.enableDamage()
        var buffer = Data()
        let writer: FrameRingWriter
        do {
            let first = FrameScaler.fit(try await source.nextFrame(timeout: RingOp.firstFrameTimeout),
                                        maxLongSide: maxLongSide, buffer: &buffer)
            try Task.checkCancellation()
            stop()
            epoch &+= 1
            writer = try factory.make(for: first, epoch: epoch)
            writer.publish(first, orientationDegrees: writer.orientationDegrees)
        } catch {
            // The first capture registered damage; no pump will own this source.
            source.stopDamage()
            throw error
        }
        generation += 1
        let stats = RingStatsBox()
        CaptureTimings.shared.reset()
        let pump = Pump(source: source, maxLongSide: maxLongSide, pacing: factory.pacing, controller: self,
                        generation: generation, stats: stats)
        let task = Task.detached { await pump.run(writer: writer, buffer: buffer) }
        running = Running(udid: udid, maxLongSide: maxLongSide, writer: writer, pump: task, generation: generation,
                          stats: stats)
        return Self.result(writer)
    }

    /// The running ring's pump stats (zeroed, `running` false, when no ring runs).
    func statsResult() -> [String: String] {
        RingPumpStats().result(running: false, timings: CaptureTimings.Snapshot()).merging(
            running.map { $0.stats.snapshot.result(running: true, timings: CaptureTimings.shared.snapshot) } ?? [:]
        ) { _, new in new }
    }

    func stop() {
        guard let running else { return }
        running.pump.cancel()
        running.writer.close()
        self.running = nil
    }

    /// A size change: a new ring with the next epoch; the old one is retired at once (the new epoch stamped into its
    /// header, then unlinked: a reader that mapped it keeps the mapping and sees the epoch change, nothing piles up).
    /// nil = this pump was stopped meanwhile, or the ring could not be made (the pump keeps the old one and retries;
    /// no epoch consumed).
    func resized(generation: Int, to frame: Frame) -> FrameRingWriter? {
        guard var current = running, current.generation == generation else { return nil }
        let next: FrameRingWriter
        do {
            next = try factory.make(for: frame, epoch: epoch &+ 1)
        } catch {
            log("ring resize failed: \(error)")
            return nil
        }
        epoch &+= 1
        current.writer.retire(successorEpoch: next.epoch)
        current.writer = next
        running = current
        return next
    }

    private static func result(_ writer: FrameRingWriter) -> [String: String] {
        [
            "name": writer.name, "width": String(writer.width), "height": String(writer.height),
            "bytesPerRow": String(writer.bytesPerRow), "slots": String(RingConstants.slotCount),
            "orientationDegrees": String(writer.orientationDegrees), "epoch": String(writer.epoch),
        ]
    }
}

enum RingStartError: Error {
    case maxLongSideMismatch
}

/// Damage-mode miss accounting (pure). A miss = a capture no damage asked for (the heartbeat's) that found a change
/// nothing explains; `limit` of them in a row = the display's damage events cannot be trusted: fall back to polling.
struct DamageMisses: Equatable {
    static let limit = 3
    private(set) var count = 0

    /// One compared capture. `woken`: a damage wake (or an owed one) asked for it; `resized`: it made a new ring (fold,
    /// display move: the damage registration moves with the capture); `explained`: damage arrived meanwhile (pending).
    /// True = fall back now.
    mutating func compared(changed: Bool, woken: Bool, resized: Bool, explained: () -> Bool) -> Bool {
        if woken {
            count = 0
            return false
        }
        guard changed, !resized else { return false }
        if explained() {
            count = 0
            return false
        }
        count += 1
        return count >= Self.limit
    }
}

/// What the pump carries from one iteration to the next.
private struct PumpState {
    var writer: FrameRingWriter
    var buffer: Data
    var schedule: RingSchedule
    /// Damage-driven while the source offers it and it proves reliable (`DamageMisses`), else nil = polling.
    var damage: (any DamageSignal)?
    var previousStart: Duration?
    /// A damage wake was consumed but its capture was never compared (it failed, or the resized ring could not be
    /// made): the next capture skips the damage wait (spacing and back-offs still apply) and counts as woken.
    var owed = false
    var misses = DamageMisses()
}

/// Copies frames into the ring until cancelled. Samples are due on a deadline grid `minInterval` apart (60 fps cap;
/// wake lateness and capture time are absorbed, a stall re-anchors the grid), `idleInterval` (20 Hz) once nothing changed for `idleAfter`, back to the cap at the first change. A sample equal to the latest
/// published slot (`matchesLatest`, memcmp) writes nothing: a heartbeat at most every `heartbeatInterval` instead.
/// `timedOut` = heartbeat (the source already waited 1 s), `busy` = 50 ms back-off, other failures (device gone /
/// not booted) = 1 s back-off, no heartbeat. Copies: the source packs the surface into its buffer (unavoidable: the
/// IOSurface is locked only inside the capture, and the `frame` op shares that path), then ONE copy into the slot when
/// unscaled (the packed frame is already tight BGRA at the ring's bytesPerRow); scaling writes a small buffer first.
private struct Pump: Sendable {
    let source: any FrameSource
    let maxLongSide: Int?
    let pacing: RingPacing
    let controller: RingController
    let generation: Int
    let stats: RingStatsBox

    func run(writer initial: FrameRingWriter, buffer initialBuffer: Data) async {
        var state = PumpState(writer: initial, buffer: initialBuffer, schedule: RingSchedule(now: pacing.now()),
                              damage: source.damage)
        // Cancelled = stopped: the controller closes the ring too (close is idempotent). The damage registration goes
        // with the pump.
        defer {
            state.writer.close()
            source.stopDamage()
        }
        while !Task.isCancelled {
            var captureStart: Duration?
            do {
                let woken = try await waitForSample(&state)
                let start = pacing.now()
                if let previous = state.previousStart { stats.update { $0.recordPeriod(start - previous) } }
                state.previousStart = start
                captureStart = start
                let raw = try await source.nextFrame(timeout: RingOp.frameTimeout)
                let captured = pacing.now()
                stats.update { $0.recordCapture(captured - start); $0.samples += 1 }
                captureStart = nil
                let frame = FrameScaler.fit(raw, maxLongSide: maxLongSide, buffer: &state.buffer)
                if maxLongSide != nil {
                    let scaled = pacing.now()
                    stats.update { $0.recordScale(scaled - captured) }
                }
                guard let resized = await fitRing(to: frame, &state) else {
                    try await pacing.sleep(RingOp.unavailableBackoff)
                    continue
                }
                try Task.checkCancellation()
                state.owed = false
                let changed = deliver(frame, &state)
                if let signal = state.damage,
                   state.misses.compared(changed: changed, woken: woken, resized: resized, explained: { signal.pendingDamage() }) {
                    fallBack(&state)
                }
            } catch FrameError.timedOut {
                recordFailure(captureStart) { $0.timeouts += 1; $0.heartbeats += 1 }
                state.writer.heartbeat()
                state.schedule.lastBeat = pacing.now()
            } catch FrameError.busy {
                recordFailure(captureStart) { $0.busy += 1 }
                try? await pacing.sleep(RingOp.busyBackoff)
            } catch is CancellationError {
                return
            } catch {
                recordFailure(captureStart) { $0.errors += 1 }
                try? await pacing.sleep(RingOp.unavailableBackoff)
            }
        }
    }

    /// Waits until the next sample is due; true = damage (or an owed wake) asked for it. Damage mode: the damage wait
    /// (skipped while a capture is owed; on a static screen it times out when the heartbeat is due), then
    /// `damageSpacing` since the previous start. Polling: the deadline grid.
    private func waitForSample(_ state: inout PumpState) async throws -> Bool {
        guard let signal = state.damage else {
            let wait = state.schedule.nextWait(now: pacing.now())
            if wait > .zero {
                let before = pacing.now()
                try await pacing.sleep(wait)
                let overshoot = pacing.now() - before - wait
                stats.update { $0.recordOvershoot(overshoot) }
            }
            return false
        }
        if !state.owed {
            let untilBeat = RingOp.heartbeatInterval - (pacing.now() - state.schedule.lastBeat)
            let woken = try await signal.next(timeout: max(.milliseconds(1), untilBeat))
            let events = signal.eventCount
            stats.update {
                $0.damageEvents = events
                if woken { $0.damageWakes += 1 }
            }
            if woken { state.owed = true }
        }
        if let previousStart = state.previousStart {
            let rest = RingOp.damageSpacing - (pacing.now() - previousStart)
            if rest > .zero { try await pacing.sleep(rest) }
        }
        return state.owed
    }

    /// A frame of another size needs a new ring: true = made (the writer switched), false = same size, nil = could not
    /// be made (the old ring stays; the caller backs off).
    private func fitRing(to frame: Frame, _ state: inout PumpState) async -> Bool? {
        let writer = state.writer
        guard frame.width != writer.width || frame.height != writer.height || frame.bytesPerRow != writer.bytesPerRow
        else { return false }
        guard let next = await controller.resized(generation: generation, to: frame) else { return nil }
        state.writer = next
        return true
    }

    /// Publishes a changed frame (true); an unchanged one writes nothing but a due heartbeat (false).
    private func deliver(_ frame: Frame, _ state: inout PumpState) -> Bool {
        if state.writer.matchesLatest(frame) {
            stats.update { $0.unchanged += 1 }
            if state.schedule.heartbeatDue(now: pacing.now()) {
                state.writer.heartbeat()
                stats.update { $0.heartbeats += 1 }
            }
            return false
        }
        let publishStart = pacing.now()
        state.writer.publish(frame, orientationDegrees: state.writer.orientationDegrees)
        let published = pacing.now()
        stats.update { $0.recordPublish(published - publishStart) }
        state.schedule.changed(now: published)
        return true
    }

    /// `DamageMisses.limit` unexplained changes in a row: this display's damage callbacks cannot be trusted.
    private func fallBack(_ state: inout PumpState) {
        log("damage events missed \(DamageMisses.limit) changes in a row: polling")
        state.damage = nil
        state.owed = false
        source.stopDamage()
        stats.update { $0.damageFallback = 1 }
        state.schedule = RingSchedule(now: pacing.now())
    }

    /// A failed `nextFrame` still took time: count it as a completed (failed) sample. `captureStart` nil = the failure
    /// came from somewhere other than the capture (sleep, backoff): nothing to add.
    private func recordFailure(_ captureStart: Duration?, _ count: (inout RingPumpStats) -> Void) {
        guard let captureStart else { return }
        let elapsed = pacing.now() - captureStart
        stats.update {
            $0.recordCapture(elapsed)
            $0.samples += 1
            count(&$0)
        }
    }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data("percolator-sim-worker: \(message)\n".utf8))
}

extension WorkerOpTable {
    /// Registers `ringStart {maxLongSide?}` → `{name, width, height, bytesPerRow, slots, orientationDegrees, epoch}`
    /// (idempotent: a running ring is returned as is; a different `maxLongSide` for it is refused) and `ringStop` →
    /// `{}`, `ringStats` → the pump's counters and timings (`RingPumpStats.result`; zeroed with `running:"false"` when
    /// no ring runs; no capability needed). `ringStart` needs the `framebuffer` capability.
    public func withRing(_ provider: some FrameSourceProvider, ring: RingFactory = .live) -> WorkerOpTable {
        let controller = RingController(provider: provider, factory: ring)
        let developerDir = self.developerDir
        let loader = self.loader
        return registering("ringStart") { request in
            guard case .success(let maxLongSide) = RingOp.maxLongSide(request.args) else {
                return .failure(request.id, "invalid maxLongSide")
            }
            guard provider.isAvailable(loader()) else { return .failure(request.id, "framebuffer unavailable") }
            do {
                let result = try await controller.start(
                    udid: request.udid, maxLongSide: maxLongSide, developerDir: developerDir.value
                )
                return .success(request.id, result)
            } catch RingStartError.maxLongSideMismatch {
                return .failure(request.id, "ring already started with a different maxLongSide")
            } catch let error as FrameError {
                return .failure(request.id, error.description)
            } catch is CancellationError {
                return .failure(request.id, "cancelled")
            } catch {
                return .failure(request.id, "\(error)")
            }
        }
        .registering("ringStop") { request in
            await controller.stop()
            return .success(request.id, [:])
        }
        .registering("ringStats") { request in
            .success(request.id, await controller.statsResult())
        }
    }
}
