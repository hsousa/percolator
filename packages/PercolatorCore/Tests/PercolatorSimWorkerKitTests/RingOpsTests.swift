import Darwin
import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// One scripted `nextFrame` outcome. After the script the source waits for cancellation (a quiet device).
private enum Step: Sendable {
    case frame(Frame)
    case fail(FrameError)
}

private final class ScriptedSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [Step]
    private var calls = 0

    init(_ steps: [Step]) { self.steps = steps }

    var callCount: Int { lock.withLock { calls } }

    func nextFrame(timeout: Duration) async throws -> Frame {
        let step: Step? = lock.withLock {
            calls += 1
            return steps.isEmpty ? nil : steps.removeFirst()
        }
        switch step {
        case .frame(let frame): return frame
        case .fail(let error): throw error
        case nil:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
    }
}

/// Virtual-time source: `script(call, now)` decides each `nextFrame` (call 0 = `ringStart`'s first frame); nil parks
/// the source until cancelled (`parked` turns true), freezing the pump so the test can inspect the ring.
private final class ClockedSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: VirtualClock
    private let script: @Sendable (Int, Duration) async -> Step?
    private var calls = 0
    private var isParked = false

    init(clock: VirtualClock, script: @escaping @Sendable (Int, Duration) async -> Step?) {
        self.clock = clock
        self.script = script
    }

    var parked: Bool { lock.withLock { isParked } }
    var callCount: Int { lock.withLock { calls } }

    func nextFrame(timeout: Duration) async throws -> Frame {
        let call: Int = lock.withLock {
            defer { calls += 1 }
            return calls
        }
        switch await script(call, clock.now) {
        case .frame(let frame):
            await Task.yield()
            return frame
        case .fail(let error):
            await Task.yield()
            throw error
        case nil:
            lock.withLock { isParked = true }
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
    }
}

private final class RingProvider: FrameSourceProvider, @unchecked Sendable {
    let available: Bool
    let sources: @Sendable () -> any FrameSource
    let onMake: (@Sendable (String) -> Void)?

    init(available: Bool = true, source: any FrameSource) {
        self.available = available
        sources = { source }
        onMake = nil
    }

    /// A new source per `makeSource` (each ring start gets its own script); `onMake` sees the udid first.
    init(sources: @escaping @Sendable () -> any FrameSource, onMake: (@Sendable (String) -> Void)? = nil) {
        available = true
        self.sources = sources
        self.onMake = onMake
    }

    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { available }
    func makeSource(udid: String, developerDir: String) async throws -> any FrameSource {
        onMake?(udid)
        return sources()
    }
}

/// Virtual time: `sleep` advances it at once (recording when and how long), `now` reads it.
private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var elapsed: Duration = .zero
    private var slept: [(at: Duration, length: Duration)] = []

    var now: Duration { lock.withLock { elapsed } }
    var sleeps: [Duration] { lock.withLock { slept.map(\.length) } }
    var timedSleeps: [(at: Duration, length: Duration)] { lock.withLock { slept } }

    func sleep(_ duration: Duration) async throws {
        lock.withLock {
            slept.append((elapsed, duration))
            elapsed += duration
        }
        await Task.yield()
        try Task.checkCancellation()
    }

    var pacing: RingPacing {
        RingPacing(now: { self.now }, sleep: { try await self.sleep($0) })
    }
}

/// Records the names it hands out (`scripted` names are used first, in order: nil = a fresh one); its rings register
/// in a private registry, never `.shared`.
private final class RecordingNames: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = []
    private var scripted: [String?]
    let registry = RingRegistry()
    let clock = VirtualClock()

    init(scripted: [String?] = []) { self.scripted = scripted }

    var names: [String] { lock.withLock { made } }

    var factory: RingFactory {
        RingFactory(makeName: {
            self.lock.withLock {
                let name = (self.scripted.isEmpty ? nil : self.scripted.removeFirst()) ?? testRingName()
                self.made.append(name)
                return name
            }
        }, pacing: clock.pacing, registry: registry)
    }
}

private let udid = "7E1A2B3C-0000-4000-8000-000000000002"
private let otherUDID = "7E1A2B3C-0000-4000-8000-000000000003"

private func frame(width: Int = 4, height: Int = 2, fill: UInt8 = 1) -> Frame {
    Frame(width: width, height: height, bytesPerRow: width * 4, pixels: Data(repeating: fill, count: width * height * 4))
}

/// A frame that differs from the previous call's (fill cycles 2…201).
private func changing(_ call: Int) -> Frame { frame(fill: UInt8(2 + call % 200)) }

private func start(
    _ ops: WorkerOpTable, id: Int = 1, udid device: String = udid, args: [String: String] = [:]
) async -> WorkerReply {
    await ops.handle(WorkerRequest(id: id, op: "ringStart", udid: device, args: args))
}

/// Publishes so far = the sum of the slots' seqs / 2 (each publish adds 2 to one slot's seq).
private func publishes(_ probe: borrowing RingProbe) -> Int {
    (0..<RingConstants.slotCount).reduce(0) { $0 + Int(probe.seq($1)) } / 2
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
    /// Real-time wait (the pump is suspended meanwhile, so virtual time stands still).
    func wait() async {
        while !isSet { do { try await Task.sleep(for: .milliseconds(1)) } catch { break } }
    }
}

private func stop(_ ops: WorkerOpTable, id: Int = 99) async -> WorkerReply {
    await ops.handle(WorkerRequest(id: id, op: "ringStop", udid: udid))
}

/// Polls (real time) until `condition` holds or 5 s pass.
private func eventually(_ condition: () throws -> Bool) async throws -> Bool {
    for _ in 0..<1_000 {
        if try condition() { return true }
        try await Task.sleep(for: .milliseconds(5))
    }
    return try condition()
}

private func isUnlinked(_ name: String) -> Bool {
    do {
        Darwin.close(try SharedMemory.openReadOnly(name: name))
        return false
    } catch {
        return (error as? SharedMemoryError)?.code == ENOENT
    }
}

@Suite(.timeLimit(.minutes(1))) struct RingOpsTests {
    private func table(_ provider: RingProvider, _ names: RecordingNames) -> WorkerOpTable {
        WorkerOpTable(developerDir: "/Dev", loader: { nil }).withRing(provider, ring: names.factory)
    }

    @Test func refusesWithoutTheFramebufferCapability() async {
        let names = RecordingNames()
        let reply = await start(table(RingProvider(available: false, source: ScriptedSource([])), names))
        #expect(!reply.ok)
        #expect(reply.message?.hasPrefix("framebuffer unavailable") == true)
        #expect(names.names.isEmpty)
    }

    @Test func repliesWithTheRingAndPublishesTheFirstFrame() async throws {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(frame(fill: 9))])), names)
        let reply = await start(ops, id: 4)
        #expect(reply.id == 4)
        #expect(reply.ok)
        let name = try #require(names.names.first)
        #expect(reply.result == [
            "name": name, "width": "4", "height": "2", "bytesPerRow": "16", "slots": "3",
            "orientationDegrees": "0", "epoch": "1",
        ])
        let probe = try RingProbe(name: name)
        #expect(probe.frameCounter == 1)
        #expect(probe.slot(probe.latest) == frame(fill: 9).pixels)
        _ = await stop(ops)
    }

    @Test func aSecondStartReturnsTheSameRing() async throws {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(frame())])), names)
        let first = await start(ops, id: 1)
        let second = await start(ops, id: 2)
        #expect(second.ok)
        #expect(second.result == first.result)
        #expect(names.names.count == 1)
        _ = await stop(ops)
    }

    @Test func stopUnlinksTheRing() async throws {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(frame())])), names)
        _ = await start(ops)
        let name = try #require(names.names.first)
        #expect(!isUnlinked(name))
        let reply = await stop(ops, id: 5)
        #expect(reply == .success(5, [:]))
        #expect(isUnlinked(name))
        #expect(names.registry.count == 0)
        #expect(await stop(ops, id: 6) == .success(6, [:]))
    }

    @Test func theRegistryUnlinksARunningRing() async throws {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(frame())])), names)
        _ = await start(ops)
        let name = try #require(names.names.first)
        names.registry.closeAll()
        #expect(isUnlinked(name))
        _ = await stop(ops)
    }

    @Test func aTimeoutIsAHeartbeat() async throws {
        let names = RecordingNames()
        let source = ScriptedSource([.frame(frame(fill: 5)), .fail(.timedOut), .fail(.timedOut)])
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        let probe = try RingProbe(name: try #require(names.names.first))
        let latest = probe.latest
        #expect(try await eventually { probe.frameCounter == 3 })
        #expect(probe.latest == latest)
        _ = await stop(ops)
    }

    @Test func busyBacksOff() async throws {
        let names = RecordingNames()
        let source = ScriptedSource([.frame(frame()), .fail(.busy), .frame(frame(fill: 2))])
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        let probe = try RingProbe(name: try #require(names.names.first))
        #expect(try await eventually { probe.frameCounter == 2 })
        #expect(names.clock.sleeps.contains(.milliseconds(50)))
        _ = await stop(ops)
    }

    @Test func aSizeChangeRetiresTheOldRingAtOnce() async throws {
        let names = RecordingNames()
        let mapped = Flag()
        let source = ClockedSource(clock: names.clock) { call, _ in
            switch call {
            case 0: return .frame(frame())
            case 1:
                await mapped.wait()
                return .frame(frame(width: 2, height: 2, fill: 7))
            default: return nil
            }
        }
        let ops = table(RingProvider(source: source), names)
        let first = await start(ops, id: 1)
        let old = try #require(names.names.first)
        // A reader that mapped the old ring before the resize.
        let oldProbe = try RingProbe(name: old)
        mapped.set()
        #expect(try await eventually { source.parked })
        try #require(names.names.count == 2)
        let new = names.names[1]
        // The old name is unlinked immediately; its mapped reader sees the new epoch stamped into it.
        #expect(isUnlinked(old))
        #expect(oldProbe.u32(RingConstants.epochOffset) == 2)
        #expect(names.registry.count == 1)
        let newProbe = try RingProbe(name: new)
        #expect(newProbe.frameCounter == 1)
        #expect(newProbe.u32(RingConstants.epochOffset) == 2)
        #expect(newProbe.slot(newProbe.latest) == frame(width: 2, height: 2, fill: 7).pixels)
        let second = await start(ops, id: 2)
        #expect(second.result?["name"] == new)
        #expect(second.result?["epoch"] == "2")
        #expect(second.result?["width"] == "2")
        #expect(first.result?["name"] == old)
        _ = await stop(ops)
        #expect(isUnlinked(new))
    }

    @Test func aFailedResizeBacksOffAndRetriesWithoutLeaking() async throws {
        // The second name is taken (make throws EEXIST): the pump keeps the current ring, backs off 1 s, retries.
        let taken = testRingName()
        let blocker = try FrameRingWriter(name: taken, width: 1, height: 1, bytesPerRow: 4, orientationDegrees: 0,
                                          epoch: 1, registry: RingRegistry())
        defer { blocker.close() }
        let names = RecordingNames(scripted: [nil, taken, nil])
        let resized = frame(width: 2, height: 2, fill: 7)
        let source = ClockedSource(clock: names.clock) { call, now in
            call == 0 ? .frame(frame()) : now < .seconds(5) ? .frame(resized) : nil
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let made = names.names
        try #require(made.count == 3)
        #expect(made[1] == taken)
        #expect(names.clock.sleeps.contains(.seconds(1)))
        #expect(isUnlinked(made[0]))
        #expect(names.registry.count == 1)
        let probe = try RingProbe(name: made[2])
        // The failed attempt did not consume an epoch.
        #expect(probe.u32(RingConstants.epochOffset) == 2)
        #expect(probe.slot(probe.latest) == resized.pixels)
        _ = await stop(ops)
        #expect(names.registry.count == 0)
        #expect(isUnlinked(made[2]))
    }

    @Test func aStaticScreenPublishesOnceThenHeartbeatsAt1Hz() async throws {
        let names = RecordingNames()
        let source = ClockedSource(clock: names.clock) { _, now in now < .seconds(10) ? .frame(frame(fill: 1)) : nil }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        let probe = try RingProbe(name: try #require(names.names.first))
        #expect(try await eventually { source.parked })
        #expect(publishes(probe) == 1)
        // 1 publish + one heartbeat per second while unchanged.
        #expect(probe.frameCounter >= 9)
        #expect(probe.frameCounter <= 11)
        // Sampling backs off from the 60 fps cap to 20 Hz after ~1 s without a change.
        let sleeps = names.clock.timedSleeps
        #expect(sleeps.filter { $0.at < .milliseconds(900) }.allSatisfy { $0.length == RingOp.minInterval })
        #expect(sleeps.filter { $0.at > .milliseconds(1_100) }.allSatisfy { $0.length == RingOp.idleInterval })
        #expect(RingOp.idleInterval == .milliseconds(50))
        _ = await stop(ops)
        // Stopped = the pump is gone: virtual time and the source stand still.
        let stoppedAt = names.clock.now, calls = source.callCount
        try await Task.sleep(for: .milliseconds(100))
        #expect(names.clock.now == stoppedAt)
        #expect(source.callCount == calls)
    }

    @Test func aChangedFrameResumesPublishingAtTheCap() async throws {
        let names = RecordingNames()
        // Static until 3 s, a new frame every sample for 1 s, then parked.
        let source = ClockedSource(clock: names.clock) { call, now in
            if now < .seconds(3) { return .frame(frame(fill: 1)) }
            return now < .seconds(4) ? .frame(changing(call)) : nil
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        let probe = try RingProbe(name: try #require(names.names.first))
        #expect(try await eventually { source.parked })
        let changed = publishes(probe) - 1
        // ≤ 60 per second, and back at the cap (not the 20 Hz idle rate) right after the first change.
        #expect(changed <= 60)
        #expect(changed >= 50)
        let afterChange = try #require(names.clock.timedSleeps.first { $0.at >= .seconds(3) })
        #expect(afterChange.length == RingOp.minInterval)
        _ = await stop(ops)
    }

    @Test func capsAFloodOfChangingFramesAt60PerSecond() async throws {
        let names = RecordingNames()
        let source = ClockedSource(clock: names.clock) { call, now in now < .seconds(2) ? .frame(changing(call)) : nil }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        let probe = try RingProbe(name: try #require(names.names.first))
        #expect(try await eventually { source.parked })
        // The first frame at t=0, then at most 60 per second.
        #expect(publishes(probe) <= 1 + 2 * 60)
        #expect(publishes(probe) >= 100)
        // 60 samples span at least a second: never more than 60 per second.
        #expect(RingOp.minInterval * 60 >= .seconds(1))
        _ = await stop(ops)
    }

    @Test func anUnavailableDeviceBacksOffWithoutHeartbeatsAndRecovers() async throws {
        let names = RecordingNames()
        // Calls 1-3 fail (device not booted), call 4 recovers with a new frame, then parked.
        let source = ClockedSource(clock: names.clock) { call, _ in
            switch call {
            case 0: return .frame(frame(fill: 1))
            case 1...3: return .fail(.unavailable("device not booted"))
            case 4: return .frame(frame(fill: 2))
            default: return nil
            }
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        let probe = try RingProbe(name: try #require(names.names.first))
        #expect(try await eventually { source.parked })
        let backoffs = names.clock.sleeps.filter { $0 == RingOp.unavailableBackoff }
        #expect(backoffs.count == 3)
        // No heartbeat while unavailable (3 s passed): the counter only moved with the two publishes.
        #expect(names.clock.now >= .seconds(3))
        #expect(publishes(probe) == 2)
        #expect(probe.frameCounter == 2)
        #expect(probe.slot(probe.latest) == frame(fill: 2).pixels)
        _ = await stop(ops)
    }

    @Test func startingAnotherDeviceClosesTheOldRingFirst() async throws {
        let names = RecordingNames()
        let oldUnlinkedAtMake = Flag()
        let provider = RingProvider(sources: { ScriptedSource([.frame(frame())]) }, onMake: { device in
            if device == otherUDID, let old = names.names.first, isUnlinked(old) { oldUnlinkedAtMake.set() }
        })
        let ops = table(provider, names)
        let first = await start(ops, id: 1)
        let second = await start(ops, id: 2, udid: otherUDID)
        #expect(second.ok)
        #expect(oldUnlinkedAtMake.isSet)
        #expect(second.result?["name"] != first.result?["name"])
        #expect(second.result?["epoch"] == "2")
        #expect(names.registry.count == 1)
        _ = await stop(ops)
    }

    @Test func aDifferentMaxLongSideForTheRunningRingIsRefused() async throws {
        let names = RecordingNames()
        let ops = table(RingProvider(sources: { ScriptedSource([.frame(frame())]) }), names)
        let first = await start(ops, id: 1, args: ["maxLongSide": "64"])
        #expect(first.ok)
        #expect(await start(ops, id: 2, args: ["maxLongSide": "128"])
            == .failure(2, "ring already started with a different maxLongSide"))
        #expect(await start(ops, id: 3, args: ["maxLongSide": "64"]).result == first.result)
        #expect(await start(ops, id: 4).result == first.result)
        #expect(names.names.count == 1)
        _ = await stop(ops)
        _ = await start(ops, id: 5)
        #expect(await start(ops, id: 6, args: ["maxLongSide": "64"])
            == .failure(6, "ring already started with a different maxLongSide"))
        _ = await stop(ops)
    }

    @Test(arguments: ["63", "8193", "abc", "1.5", "-64"])
    func rejectsABadMaxLongSide(value: String) async {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(frame())])), names)
        let reply = await start(ops, id: 3, args: ["maxLongSide": value])
        #expect(reply == .failure(3, "invalid maxLongSide"))
        #expect(names.names.isEmpty)
    }

    @Test func downscalesWhenTheLongSideExceedsMaxLongSide() async throws {
        // Each pixel's 4 bytes = (x, y, 0, 255).
        let width = 128, height = 64
        var pixels = Data(count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let index = (row * width + column) * 4
                pixels[index] = UInt8(column)
                pixels[index + 1] = UInt8(row)
                pixels[index + 3] = 255
            }
        }
        let big = Frame(width: width, height: height, bytesPerRow: width * 4, pixels: pixels)
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(big)])), names)
        let reply = await start(ops, args: ["maxLongSide": "64"])
        #expect(reply.result?["width"] == "64")
        #expect(reply.result?["height"] == "32")
        #expect(reply.result?["bytesPerRow"] == "256")
        let probe = try RingProbe(name: try #require(names.names.first))
        let slot = probe.slot(probe.latest)
        #expect(slot.count == 64 * 32 * 4)
        for (column, row) in [(0, 0), (10, 5), (63, 31)] {
            let index = (row * 64 + column) * 4
            #expect(slot[index] == UInt8(column * 2))
            #expect(slot[index + 1] == UInt8(row * 2))
        }
        _ = await stop(ops)
    }

    @Test func keepsNativeSizeWhenWithinMaxLongSide() async throws {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.frame(frame())])), names)
        let reply = await start(ops, args: ["maxLongSide": "64"])
        #expect(reply.result?["width"] == "4")
        _ = await stop(ops)
    }

    @Test func aFirstFrameFailureIsReported() async {
        let names = RecordingNames()
        let ops = table(RingProvider(source: ScriptedSource([.fail(.timedOut)])), names)
        let reply = await start(ops, id: 8)
        #expect(reply == .failure(8, "frame timed out"))
        #expect(names.names.isEmpty)
    }
}

/// Virtual-time source: each call costs `cost` of virtual time (`clock.sleep`), then `script(call)` decides the outcome
/// (call 0 = `ringStart`'s first frame, which only costs time too); nil parks the source until cancelled.
private final class CostedSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: VirtualClock
    private let cost: Duration
    private let script: @Sendable (Int) -> Step?
    private var calls = 0
    private var isParked = false

    init(clock: VirtualClock, cost: Duration, script: @escaping @Sendable (Int) -> Step?) {
        self.clock = clock
        self.cost = cost
        self.script = script
    }

    var parked: Bool { lock.withLock { isParked } }

    func nextFrame(timeout: Duration) async throws -> Frame {
        let call: Int = lock.withLock {
            defer { calls += 1 }
            return calls
        }
        guard let step = script(call) else {
            lock.withLock { isParked = true }
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
        try await clock.sleep(cost)
        switch step {
        case .frame(let frame): return frame
        case .fail(let error): throw error
        }
    }
}

/// Virtual-time source that records when each `nextFrame` call started (call 0 = `ringStart`'s first frame); each call
/// costs `cost(call)` of virtual time; `frame(call, now)` nil parks the source until cancelled.
private final class TimedSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: VirtualClock
    private let cost: @Sendable (Int) -> Duration
    private let frame: @Sendable (Int, Duration) -> Frame?
    private var started: [Duration] = []
    private var isParked = false

    init(clock: VirtualClock, cost: @escaping @Sendable (Int) -> Duration, frame: @escaping @Sendable (Int, Duration) -> Frame?) {
        self.clock = clock
        self.cost = cost
        self.frame = frame
    }

    /// Every call costs `cost`.
    convenience init(clock: VirtualClock, fixedCost cost: Duration, frame: @escaping @Sendable (Int, Duration) -> Frame?) {
        self.init(clock: clock, cost: { _ in cost }, frame: frame)
    }

    var parked: Bool { lock.withLock { isParked } }
    /// Start times of the pump's samples (without `ringStart`'s first frame).
    var starts: [Duration] { lock.withLock { Array(started.dropFirst()) } }

    func nextFrame(timeout: Duration) async throws -> Frame {
        let now = clock.now
        let call: Int = lock.withLock {
            started.append(now)
            return started.count - 1
        }
        guard let result = frame(call, now) else {
            lock.withLock { isParked = true }
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
        try await clock.sleep(cost(call))
        return result
    }
}

/// Pacing whose sleeps wake `late` after the requested time (the live `Task.sleep` overshoot).
private func latePacing(_ clock: VirtualClock, late: Duration) -> RingPacing {
    RingPacing(now: { clock.now }, sleep: { try await clock.sleep($0 + late) })
}

private func gaps(_ starts: [Duration]) -> [Duration] { zip(starts.dropFirst(), starts).map { $0 - $1 } }

extension RingOpsTests {
    /// #347: the sleep overshoot (~2.3 ms) and the capture (~2 ms) used to add to every period (~21 ms = 47/s).
    @Test func lateWakesAndCapturesDoNotStretchThePeriod() async throws {
        let names = RecordingNames()
        var factory = names.factory
        factory.pacing = latePacing(names.clock, late: .microseconds(2_300))
        let clock = names.clock
        let source = TimedSource(clock: clock, fixedCost: .milliseconds(2)) { call, now in
            now < .seconds(1) ? changing(call) : nil
        }
        let ops = WorkerOpTable(developerDir: "/Dev", loader: { nil }).withRing(RingProvider(source: source), ring: factory)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let starts = source.starts.filter { $0 < .seconds(1) }
        #expect(starts.count >= 59)
        #expect(starts.count <= 60)
        // Every period is exactly the cap interval: never faster, never stretched.
        for gap in gaps(starts) { #expect(gap >= RingOp.minInterval - .microseconds(10)) }
        for gap in gaps(starts) { #expect(gap <= RingOp.minInterval + .microseconds(10)) }
        _ = await stop(ops)
    }

    @Test func aSlowCaptureIsFollowedByNoBurst() async throws {
        let names = RecordingNames()
        var factory = names.factory
        factory.pacing = latePacing(names.clock, late: .microseconds(2_300))
        let clock = names.clock
        let source = TimedSource(clock: clock, cost: { $0 == 20 ? .milliseconds(100) : .milliseconds(2) }, frame: { call, now in
            now < .milliseconds(1_500) ? changing(call) : nil
        })
        let ops = WorkerOpTable(developerDir: "/Dev", loader: { nil }).withRing(RingProvider(source: source), ring: factory)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let starts = source.starts
        let all = gaps(starts)
        #expect(all.count > 60)
        try #require(all.count > 20)
        // The slow sample (pump sample 20) is followed by a pause of a whole interval, never a catch-up burst.
        #expect(all.allSatisfy { $0 * 2 >= RingOp.minInterval })
        #expect(all[20] >= RingOp.minInterval)
        // And pacing is back to the cap afterwards.
        #expect(all.suffix(40).allSatisfy { $0 >= RingOp.minInterval - .microseconds(10) })
        // No more than 60 samples in any second.
        for (index, begin) in starts.enumerated() {
            #expect(starts[index...].prefix { $0 < begin + .seconds(1) }.count <= 61)
        }
        _ = await stop(ops)
    }

    @Test func idleSamplingStaysAtTheIdleIntervalWithLateWakes() async throws {
        let names = RecordingNames()
        var factory = names.factory
        factory.pacing = latePacing(names.clock, late: .microseconds(2_300))
        let clock = names.clock
        let source = TimedSource(clock: clock, fixedCost: .milliseconds(2)) { _, now in
            now < .seconds(3) ? frame(fill: 1) : nil
        }
        let ops = WorkerOpTable(developerDir: "/Dev", loader: { nil }).withRing(RingProvider(source: source), ring: factory)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let late = gaps(source.starts.filter { $0 > .milliseconds(1_200) })
        #expect(late.count > 20)
        for gap in late {
            #expect(gap >= RingOp.idleInterval - .microseconds(10))
            #expect(gap <= RingOp.idleInterval + .microseconds(10))
        }
        _ = await stop(ops)
    }
}

/// Virtual-time damage signal: damage arrives at the given absolute times; `next` advances the clock to the first
/// arrival (or the timeout) and consumes every arrival up to then (coalescing).
private final class FakeDamage: DamageSignal, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: VirtualClock
    private let arrivals: [Duration]
    private var consumed = 0

    init(clock: VirtualClock, arrivals: [Duration]) {
        self.clock = clock
        self.arrivals = arrivals
    }

    func next(timeout: Duration) async throws -> Bool {
        let now = clock.now
        let deadline = now + timeout
        let upcoming = lock.withLock { consumed < arrivals.count ? arrivals[consumed] : nil }
        guard let arrival = upcoming, arrival <= deadline else {
            try await clock.sleep(timeout)
            return false
        }
        if arrival > now { try await clock.sleep(arrival - now) }
        let at = clock.now
        lock.withLock { while consumed < arrivals.count, arrivals[consumed] <= at { consumed += 1 } }
        return true
    }

    func pendingDamage() -> Bool {
        let now = clock.now
        return lock.withLock { consumed < arrivals.count && arrivals[consumed] <= now }
    }

    /// Arrivals up to now (raw events, before coalescing).
    var eventCount: Int {
        let now = clock.now
        return arrivals.prefix { $0 <= now }.count
    }
}

/// Virtual-time source with damage: `script(call, now)` decides each `nextFrame` (call 0 = `ringStart`'s first frame;
/// nil parks it until cancelled), every call (failures too) costs `cost`. Records the pump's sample starts.
private final class StepDamageSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: VirtualClock
    private let cost: Duration
    private let script: @Sendable (Int, Duration) -> Step?
    let signal: FakeDamage
    private var started: [Duration] = []
    private var isParked = false
    private var stops = 0

    init(clock: VirtualClock, arrivals: [Duration], cost: Duration = .milliseconds(2),
         script: @escaping @Sendable (Int, Duration) -> Step?) {
        self.clock = clock
        self.cost = cost
        self.script = script
        signal = FakeDamage(clock: clock, arrivals: arrivals)
    }

    var parked: Bool { lock.withLock { isParked } }
    var starts: [Duration] { lock.withLock { Array(started.dropFirst()) } }
    var stopCount: Int { lock.withLock { stops } }
    var damage: (any DamageSignal)? { signal }
    func stopDamage() { lock.withLock { stops += 1 } }
    private var enables = 0
    private var enabledAtFirstCall: Bool?
    var enableCount: Int { lock.withLock { enables } }
    /// Whether `enableDamage` came before `ringStart`'s first capture (the one that registers on the live source).
    var enabledBeforeFirstFrame: Bool? { lock.withLock { enabledAtFirstCall } }
    func enableDamage() { lock.withLock { enables += 1 } }

    func nextFrame(timeout: Duration) async throws -> Frame {
        let now = clock.now
        let call: Int = lock.withLock {
            if started.isEmpty { enabledAtFirstCall = enables > 0 }
            started.append(now)
            return started.count - 1
        }
        guard let step = script(call, now) else {
            lock.withLock { isParked = true }
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
        try await clock.sleep(cost)
        switch step {
        case .frame(let frame): return frame
        case .fail(let error): throw error
        }
    }
}

/// A `TimedSource` that offers damage events (nil = a display without them).
private final class DamagedSource: FrameSource, @unchecked Sendable {
    let inner: TimedSource
    let signal: (any DamageSignal)?
    private let lock = NSLock()
    private var stops = 0

    init(_ inner: TimedSource, signal: (any DamageSignal)?) {
        self.inner = inner
        self.signal = signal
    }

    var stopCount: Int { lock.withLock { stops } }
    var damage: (any DamageSignal)? { signal }
    func stopDamage() { lock.withLock { stops += 1 } }
    func nextFrame(timeout: Duration) async throws -> Frame { try await inner.nextFrame(timeout: timeout) }
}

private func ms(_ value: Double) -> Duration { .nanoseconds(Int(value * 1_000_000)) }

/// Within a microsecond (`Duration` components of a negative value are not a plain sign).
private func near(_ a: Duration, _ b: Duration) -> Bool { abs(RingPumpStats.seconds(a - b)) < 1e-6 }

extension RingOpsTests {
    private func damaged(
        _ names: RecordingNames, arrivals: [Duration], cost: Duration = .milliseconds(2),
        frame: @escaping @Sendable (Int, Duration) -> Frame?
    ) -> (WorkerOpTable, DamagedSource) {
        let inner = TimedSource(clock: names.clock, cost: { _ in cost }, frame: frame)
        let source = DamagedSource(inner, signal: FakeDamage(clock: names.clock, arrivals: arrivals))
        return (table(RingProvider(source: source), names), source)
    }

    /// #347: polling a 60 Hz surface with a free phase skips and duplicates guest frames; damage wakes capture each one.
    @Test func aDamageEventWakesACaptureAtOnce() async throws {
        let names = RecordingNames()
        let arrivals = (0..<30).map { ms(100 + 16.667 * Double($0)) }
        let (ops, source) = damaged(names, arrivals: arrivals) { call, now in
            now < .seconds(1) ? changing(call) : nil
        }
        _ = await start(ops)
        #expect(try await eventually { source.inner.parked })
        let starts = source.inner.starts.filter { $0 < .seconds(1) }
        // One capture per damage, started when the damage arrived (the wake is not stretched by any polling grid).
        #expect(starts.count == arrivals.count)
        for (start, arrival) in zip(starts, arrivals) { #expect(near(start, arrival)) }
        let result = try #require(await stats(ops).result)
        #expect(result["damageWakes"] == "30")
        _ = await stop(ops)
    }

    @Test func damageDuringACaptureYieldsOneExtraCaptureAfterTheSpacing() async throws {
        let names = RecordingNames()
        // 100: wakes; 101 and 102 land during its 2 ms capture and coalesce.
        let (ops, source) = damaged(names, arrivals: [ms(100), ms(101), ms(102)]) { call, now in
            now < .milliseconds(500) ? changing(call) : nil
        }
        _ = await start(ops)
        #expect(try await eventually { source.inner.parked })
        let starts = source.inner.starts.filter { $0 < .milliseconds(500) }
        try #require(starts.count == 2)
        #expect(near(starts[0], ms(100)))
        // The extra capture waits out RingOp.damageSpacing after the first started.
        #expect(near(starts[1] - starts[0], RingOp.damageSpacing))
        #expect(RingOp.damageSpacing == .milliseconds(8))
        // Three raw events, two wakes.
        let result = try #require(await stats(ops).result)
        #expect(result["damageEvents"] == "3")
        #expect(result["damageWakes"] == "2")
        _ = await stop(ops)
    }

    @Test func aFloodOfDamageIsBoundedBySpacing() async throws {
        let names = RecordingNames()
        let (ops, source) = damaged(names, arrivals: (0..<2_000).map { ms(100 + Double($0) * 0.5) }) { call, now in
            now < .seconds(1) ? changing(call) : nil
        }
        _ = await start(ops)
        #expect(try await eventually { source.inner.parked })
        let gap = gaps(source.inner.starts.filter { $0 < .seconds(1) })
        #expect(!gap.isEmpty)
        #expect(gap.allSatisfy { $0 >= RingOp.damageSpacing - .microseconds(10) })
        _ = await stop(ops)
    }

    @Test func withoutDamageOnlyTheHeartbeatSamples() async throws {
        let names = RecordingNames()
        let (ops, source) = damaged(names, arrivals: []) { _, now in now < .milliseconds(3_500) ? frame(fill: 1) : nil }
        _ = await start(ops)
        #expect(try await eventually { source.inner.parked })
        let starts = source.inner.starts.filter { $0 < .milliseconds(3_500) }
        // No polling while static: one capture per heartbeat second.
        #expect(starts.count == 3)
        let result = try #require(await stats(ops).result)
        #expect(result["heartbeats"] == "3")
        #expect(result["damageWakes"] == "0")
        #expect(result["damageFallback"] == "0")
        _ = await stop(ops)
    }

    @Test func framesChangingWithoutDamageFallBackToPolling() async throws {
        let names = RecordingNames()
        // The display claims damage events but none arrive while every frame differs.
        let (ops, source) = damaged(names, arrivals: []) { call, now in now < .seconds(4) ? changing(call) : nil }
        _ = await start(ops)
        #expect(try await eventually { source.inner.parked })
        let starts = source.inner.starts.filter { $0 < .seconds(4) }
        // The heartbeat captures at ~1, 2, 3 s each find an unexplained change; the third (`DamageMisses.limit`) falls
        // back -> polling at the cap from then on.
        #expect(DamageMisses.limit == 3)
        #expect(starts.first == .seconds(1) + .milliseconds(2))
        let beats = gaps(Array(starts.prefix(3)))
        #expect(beats.allSatisfy { $0 >= .seconds(1) && $0 < .seconds(1) + .milliseconds(10) })
        #expect(starts.count >= 3 + 55)
        #expect(gaps(Array(starts.dropFirst(3))).allSatisfy { $0 >= RingOp.minInterval - .microseconds(10) })
        let result = try #require(await stats(ops).result)
        #expect(result["damageFallback"] == "1")
        _ = await stop(ops)
    }

    @Test func aSourceWithoutDamagePollsAsBefore() async throws {
        let names = RecordingNames()
        let inner = TimedSource(clock: names.clock, fixedCost: .milliseconds(2)) { call, now in
            now < .milliseconds(500) ? changing(call) : nil
        }
        let source = DamagedSource(inner, signal: nil)
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { inner.parked })
        let starts = inner.starts.filter { $0 < .milliseconds(500) }
        #expect(starts.count >= 28)
        #expect(try #require(await stats(ops).result)["damageWakes"] == "0")
        _ = await stop(ops)
    }

    @Test func stoppingTheRingDropsTheDamageRegistration() async throws {
        let names = RecordingNames()
        let (ops, source) = damaged(names, arrivals: [ms(100)]) { call, now in now < .milliseconds(200) ? changing(call) : nil }
        _ = await start(ops)
        #expect(try await eventually { source.inner.parked })
        #expect(source.stopCount == 0)
        _ = await stop(ops)
        #expect(try await eventually { source.stopCount == 1 })
    }
}

private func fallback(_ ops: WorkerOpTable) async throws -> String? {
    try #require(await stats(ops).result)["damageFallback"]
}

/// Review findings I1-I4 on the damage-driven pump.
extension RingOpsTests {
    /// I1: damage that arrives while the heartbeat's capture runs explains the change it finds: no miss.
    @Test func damageDuringAHeartbeatCaptureExplainsItsChange() async throws {
        let names = RecordingNames()
        // The heartbeat capture starts at ~1.002 s and takes 2 ms; the guest redraws at 1.003 s.
        let source = StepDamageSource(clock: names.clock, arrivals: [ms(1_003)]) { call, now in
            guard now < .milliseconds(3_500) else { return nil }
            return .frame(call == 0 ? frame(fill: 1) : frame(fill: 7))
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        #expect(try await fallback(ops) == "0")
        // The pending damage still wakes one more capture right after (the redraw may postdate the capture).
        let starts = source.starts
        try #require(starts.count >= 2)
        #expect(near(starts[1] - starts[0], RingOp.damageSpacing))
        _ = await stop(ops)
    }

    @Test func fewerThanTheMissLimitOfUnexplainedChangesKeepDamage() async throws {
        let names = RecordingNames()
        // Heartbeat captures at ~1 s and ~2 s both find a change no damage announced.
        let source = StepDamageSource(clock: names.clock, arrivals: []) { call, now in
            now < .milliseconds(2_500) ? .frame(changing(call)) : nil
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        // Two captures plus the parked third.
        #expect(source.starts.count == 3)
        #expect(try await fallback(ops) == "0")
        #expect(source.stopCount == 0)
        _ = await stop(ops)
    }

    @Test func aWokenCaptureResetsTheMissCount() async throws {
        let names = RecordingNames()
        // Misses at ~1 s and ~2 s, a damage wake at 2.5 s, then misses at ~3.5 s and ~4.5 s: never 3 in a row.
        let source = StepDamageSource(clock: names.clock, arrivals: [ms(2_500)]) { call, now in
            now < .milliseconds(5_000) ? .frame(changing(call)) : nil
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        #expect(source.starts.count == 6)
        #expect(try await fallback(ops) == "0")
        _ = await stop(ops)
    }

    /// I2: a damage wake whose capture fails is owed: the next capture follows the back-off, not the heartbeat, and
    /// its change is not a miss.
    @Test(arguments: [FrameError.busy, .timedOut, .unavailable("gone")])
    func aWakeWhoseCaptureFailsIsCapturedNext(_ failure: FrameError) async throws {
        let names = RecordingNames()
        let source = StepDamageSource(clock: names.clock, arrivals: [ms(100)]) { call, now in
            switch call {
            case 0: return .frame(frame(fill: 1))
            case 1: return .fail(failure)
            default: return now < .milliseconds(3_500) ? .frame(frame(fill: 9)) : nil
            }
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let starts = source.starts
        try #require(starts.count >= 2)
        #expect(near(starts[0], ms(100)))
        let backoff: Duration = switch failure {
        case .busy: RingOp.busyBackoff
        case .timedOut: .zero
        default: RingOp.unavailableBackoff
        }
        // Retried right after the back-off (the 2 ms capture + the back-off; spacing is already over).
        #expect(near(starts[1], ms(102) + backoff + (backoff == .zero ? RingOp.damageSpacing - .milliseconds(2) : .zero)))
        #expect(try await fallback(ops) == "0")
        _ = await stop(ops)
    }

    /// I3: a resize publish (fold to the other screen, display move) is never a damage miss.
    @Test func aResizedFrameIsNotADamageMiss() async throws {
        let names = RecordingNames()
        // Misses at ~1 s and ~2 s, then the heartbeat capture at ~3 s returns the other screen's size.
        let source = StepDamageSource(clock: names.clock, arrivals: []) { call, now in
            guard now < .milliseconds(3_500) else { return nil }
            return .frame(call == 3 ? frame(width: 2, height: 2, fill: 5) : changing(call))
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        #expect(names.names.count == 2)
        #expect(source.starts.count == 4)
        #expect(try await fallback(ops) == "0")
        _ = await stop(ops)
    }

    /// I4: a `ringStart` that fails after the source was made drops its damage registration.
    @Test func aFailedFirstFrameDropsTheDamageRegistration() async throws {
        let names = RecordingNames()
        let source = StepDamageSource(clock: names.clock, arrivals: []) { _, _ in .fail(.timedOut) }
        let ops = table(RingProvider(source: source), names)
        #expect(await start(ops, id: 3) == .failure(3, "frame timed out"))
        #expect(source.stopCount == 1)
    }

    @Test func aRingThatCannotBeMadeDropsTheDamageRegistration() async throws {
        let taken = testRingName()
        let blocker = try FrameRingWriter(name: taken, width: 1, height: 1, bytesPerRow: 4, orientationDegrees: 0,
                                          epoch: 1, registry: RingRegistry())
        defer { blocker.close() }
        let names = RecordingNames(scripted: [taken])
        let source = StepDamageSource(clock: names.clock, arrivals: []) { _, _ in .frame(frame()) }
        let ops = table(RingProvider(source: source), names)
        #expect(await !start(ops).ok)
        #expect(source.stopCount == 1)
    }

    /// The pump's source opts in to damage before its first capture (the `frame` op's source never does).
    @Test func ringStartEnablesDamageBeforeTheFirstCapture() async throws {
        let names = RecordingNames()
        let source = StepDamageSource(clock: names.clock, arrivals: []) { call, _ in call == 0 ? .frame(frame()) : nil }
        let ops = table(RingProvider(source: source), names)
        #expect(await start(ops).ok)
        #expect(source.enableCount == 1)
        #expect(source.enabledBeforeFirstFrame == true)
        _ = await stop(ops)
    }

    @Test func aStoppedDamageStateNeverGoesLive() {
        let state = DamageState()
        #expect(state.stop())
        state.registered()
        #expect(!state.isLive)
        #expect(state.isStopped)
        #expect(!state.stop())
    }

    @Test func ringStatsStartFreshOnANewRing() async throws {
        let names = RecordingNames()
        let clock = names.clock
        let made = MadeSources()
        let ops = table(RingProvider(sources: {
            made.add(CostedSource(clock: clock, cost: .milliseconds(1)) { call in call < 3 ? .frame(changing(call)) : nil })
        }), names)
        _ = await start(ops)
        #expect(try await eventually { made.count == 1 && made.lastParked })
        #expect(try #require(await stats(ops).result)["published"] == "2")
        // Another device replaces the ring: its pump starts from zero (not 2 + 2).
        _ = await start(ops, udid: otherUDID)
        #expect(try await eventually { made.count == 2 && made.lastParked })
        let fresh = try #require(await stats(ops).result)
        #expect(fresh["running"] == "true")
        #expect(fresh["published"] == "2")
        #expect(fresh["samples"] == "2")
        _ = await stop(ops)
    }
}

private final class MadeSources: @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [CostedSource] = []
    var count: Int { lock.withLock { sources.count } }
    var lastParked: Bool { lock.withLock { sources.last?.parked ?? false } }
    func add(_ source: CostedSource) -> any FrameSource {
        lock.withLock { sources.append(source) }
        return source
    }
}

private func stats(_ ops: WorkerOpTable, id: Int = 50) async -> WorkerReply {
    await ops.handle(WorkerRequest(id: id, op: "ringStats", udid: udid))
}

private func seconds(_ reply: WorkerReply, _ key: String) -> Double {
    reply.result?[key].flatMap(Double.init) ?? -1
}

extension RingOpsTests {
    @Test func ringStatsCountsPublishedUnchangedHeartbeatsAndFailures() async throws {
        let names = RecordingNames()
        let cost = Duration.milliseconds(10)
        let source = CostedSource(clock: names.clock, cost: cost) { call in
            switch call {
            case 0: return .frame(frame(fill: 9))
            case 1: return .frame(frame(fill: 3))
            case 2: return .frame(frame(fill: 4))
            case 3: return .frame(frame(fill: 4))
            case 4: return .fail(.timedOut)
            case 5: return .fail(.busy)
            case 6: return .fail(.unavailable("gone"))
            default: return nil
            }
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let reply = await stats(ops)
        #expect(reply.ok)
        let result = try #require(reply.result)
        #expect(result["running"] == "true")
        #expect(result["samples"] == "6")
        #expect(result["published"] == "2")
        #expect(result["unchanged"] == "1")
        // The unchanged sample came right after a publish: no heartbeat due. The timeout is one.
        #expect(result["heartbeats"] == "1")
        #expect(result["timeouts"] == "1")
        #expect(result["busy"] == "1")
        #expect(result["errors"] == "1")
        // Every completed sample cost 10 ms of virtual time, failures included.
        #expect(abs(seconds(reply, "captureSecondsTotal") - 0.06) < 1e-6)
        #expect(abs(seconds(reply, "captureSecondsMax") - 0.01) < 1e-6)
        #expect(result["packCount"] != nil)
        _ = await stop(ops)
    }

    @Test func ringStatsMeasuresSleepOvershootAndSamplePeriod() async throws {
        let names = RecordingNames()
        var factory = names.factory
        // Every pacing sleep wakes 2 ms late.
        let clock = names.clock
        factory.pacing = RingPacing(now: { clock.now }, sleep: { try await clock.sleep($0 + .milliseconds(2)) })
        let source = CostedSource(clock: clock, cost: .milliseconds(10)) { call in
            call < 5 ? .frame(changing(call)) : nil
        }
        let ops = WorkerOpTable(developerDir: "/Dev", loader: { nil }).withRing(RingProvider(source: source), ring: factory)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        let reply = await stats(ops)
        let result = try #require(reply.result)
        #expect(result["samples"] == "4")
        #expect(result["published"] == "4")
        // A pacing sleep precedes every sample start, the parked fifth included.
        #expect(result["sleepOvershootCount"] == "5")
        #expect(abs(seconds(reply, "sleepOvershootSecondsMax") - 0.002) < 1e-6)
        #expect(abs(seconds(reply, "sleepOvershootSecondsTotal") - 0.010) < 1e-6)
        // Deadline pacing absorbs the overshoot and the 10 ms capture: starts are 1/60 s (rounded up) apart.
        #expect(result["samplePeriodCount"] == "4")
        let period = 0.016666667
        #expect(abs(seconds(reply, "samplePeriodSecondsMax") - period) < 1e-6)
        #expect(abs(seconds(reply, "samplePeriodSecondsTotal") - 4 * period) < 1e-5)
        // Publishing takes no virtual time.
        #expect(seconds(reply, "publishSecondsTotal") == 0)
        _ = await stop(ops)
    }

    @Test func ringStatsWithNoRingIsZeroed() async {
        let ops = table(RingProvider(source: ScriptedSource([])), RecordingNames())
        let reply = await stats(ops, id: 7)
        #expect(reply.id == 7)
        #expect(reply.ok)
        #expect(reply.result?["running"] == "false")
        #expect(reply.result?["samples"] == "0")
        #expect(reply.result?["published"] == "0")
        #expect(seconds(reply, "captureSecondsMax") == 0)
    }

    @Test func ringStatsReplyFormatsDurationsAsSixDecimals() {
        var value = RingPumpStats()
        value.recordCapture(.milliseconds(1500))
        value.recordPublish(.microseconds(250))
        let result = value.result(running: true, timings: CaptureTimings.Snapshot(lockTotal: 0.5, lockMax: 0.25, packTotal: 1, packMax: 0.5, count: 3))
        #expect(result["captureSecondsTotal"] == "1.500000")
        #expect(result["publishSecondsMax"] == "0.000250")
        #expect(result["published"] == "1")
        #expect(result["lockSecondsMax"] == "0.250000")
        #expect(result["packCount"] == "3")
    }

    @Test func ringStatsStartOverWithANewRingAndStopZeroesThem() async throws {
        let names = RecordingNames()
        let source = CostedSource(clock: names.clock, cost: .milliseconds(1)) { call in
            call < 3 ? .frame(changing(call)) : nil
        }
        let ops = table(RingProvider(source: source), names)
        _ = await start(ops)
        #expect(try await eventually { source.parked })
        #expect(try #require(await stats(ops).result)["published"] == "2")
        _ = await stop(ops)
        let after = try #require(await stats(ops).result)
        #expect(after["running"] == "false")
        #expect(after["published"] == "0")
    }
}
