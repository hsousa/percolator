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

    /// How long to wait before the next sample (≤ 0 = sample now).
    func wait(now: Duration) -> Duration { interval(now: now) - (now - lastSample) }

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
        var buffer = Data()
        let first = FrameScaler.fit(try await source.nextFrame(timeout: RingOp.firstFrameTimeout),
                                    maxLongSide: maxLongSide, buffer: &buffer)
        try Task.checkCancellation()
        stop()
        epoch &+= 1
        let writer = try factory.make(for: first, epoch: epoch)
        writer.publish(first, orientationDegrees: writer.orientationDegrees)
        generation += 1
        let pump = Pump(source: source, maxLongSide: maxLongSide, pacing: factory.pacing, controller: self,
                        generation: generation)
        let task = Task.detached { await pump.run(writer: writer, buffer: buffer) }
        running = Running(udid: udid, maxLongSide: maxLongSide, writer: writer, pump: task, generation: generation)
        return Self.result(writer)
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

/// Copies frames into the ring until cancelled. Samples start ≥ `minInterval` apart (60 fps cap), `idleInterval`
/// (20 Hz) once nothing changed for `idleAfter`, back to the cap at the first change. A sample equal to the latest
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

    func run(writer initial: FrameRingWriter, buffer initialBuffer: Data) async {
        var writer = initial
        var buffer = initialBuffer
        var schedule = RingSchedule(now: pacing.now())
        // Cancelled = stopped: the controller closes the ring too (close is idempotent).
        defer { writer.close() }
        while !Task.isCancelled {
            do {
                let wait = schedule.wait(now: pacing.now())
                if wait > .zero { try await pacing.sleep(wait) }
                schedule.lastSample = pacing.now()
                let frame = FrameScaler.fit(try await source.nextFrame(timeout: RingOp.frameTimeout),
                                            maxLongSide: maxLongSide, buffer: &buffer)
                if frame.width != writer.width || frame.height != writer.height || frame.bytesPerRow != writer.bytesPerRow {
                    guard let next = await controller.resized(generation: generation, to: frame) else {
                        try await pacing.sleep(RingOp.unavailableBackoff)
                        continue
                    }
                    writer = next
                }
                try Task.checkCancellation()
                if writer.matchesLatest(frame) {
                    if schedule.heartbeatDue(now: pacing.now()) { writer.heartbeat() }
                } else {
                    writer.publish(frame, orientationDegrees: writer.orientationDegrees)
                    schedule.changed(now: pacing.now())
                }
            } catch FrameError.timedOut {
                writer.heartbeat()
                schedule.lastBeat = pacing.now()
            } catch FrameError.busy {
                try? await pacing.sleep(RingOp.busyBackoff)
            } catch is CancellationError {
                return
            } catch {
                try? await pacing.sleep(RingOp.unavailableBackoff)
            }
        }
    }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data("percolator-sim-worker: \(message)\n".utf8))
}

extension WorkerOpTable {
    /// Registers `ringStart {maxLongSide?}` → `{name, width, height, bytesPerRow, slots, orientationDegrees, epoch}`
    /// (idempotent: a running ring is returned as is; a different `maxLongSide` for it is refused) and `ringStop` →
    /// `{}`. Needs the `framebuffer` capability.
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
    }
}
