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
        while !isSet { try? await Task.sleep(for: .milliseconds(1)) }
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

struct RingOpsTests {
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
        #expect(names.names.count == 2)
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
        #expect(made.count == 3)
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
