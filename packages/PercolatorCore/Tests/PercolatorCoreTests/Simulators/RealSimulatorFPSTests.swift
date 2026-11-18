import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Opt-in (`PERCOLATOR_SIM_FPS=1`): how many pictures per second the real worker's ring pump publishes while the guest
/// animates (#347 baseline). `PERCOLATOR_SIM_UDID=<udid>` measures that EXISTING booted device (only attach/detach,
/// never shutdown/erase; the swipes land on whatever it shows); without it the test creates, boots and deletes its own
/// device like `RealSimulatorTests`. Prints one `SIMFPS` line (read the test output). Skipped otherwise.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_SIM_FPS"] == "1"), .timeLimit(.minutes(5)))
struct RealSimulatorFPSTests {
    private static let duration = Duration.seconds(10)
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    @Test func ringPublishRateWhileTheGuestAnimates() async throws {
        let executable = try #require(BundledExecutable.locate("percolator-sim-worker"), "percolator-sim-worker isn't built")
        let environment = ProcessInfo.processInfo.environment
        let scratch = RealSimulatorTests()
        let existing = environment["PERCOLATOR_SIM_UDID"].flatMap { $0.isEmpty ? nil : $0 }
        // Set as soon as the scratch device exists: a failed boot still deletes it below.
        var created: String?
        var client: SimWorkerClient?
        var thrown: (any Error)?
        do {
            let udid: String
            if let existing {
                udid = existing
            } else {
                udid = try await scratch.createDevice()
                created = udid
                _ = try await scratch.simctl.run(["boot", udid])
                _ = try await scratch.simctl.run(["bootstatus", udid, "-b"])
            }
            let worker = SimWorkerClient(executable: executable, udid: udid)
            client = worker
            try await measure(udid: udid, client: worker)
        } catch {
            thrown = error
        }
        // Detached: a tripped `.timeLimit` cancels this task. A device we did not create is never shut down.
        let simctl = scratch.simctl
        await Task.detached { [client, created] in
            await client?.stop()
            if let created {
                _ = try? await simctl.run(["shutdown", created])
                _ = try? await simctl.run(["delete", created])
            }
        }.value
        if let thrown { throw thrown }
    }

    private func measure(udid: String, client: SimWorkerClient) async throws {
        let service = SimulatorService(simctl: ProcessSimctlRunner(deadline: .seconds(240)), workerFactory: { _ in client },
                                       attachments: RecordingAttacher())
        let params = SimulatorDeviceParams(sessionID: session, udid: udid)
        var attached: SimulatorAttached?
        // The display may come up a moment after boot: re-attach (2 s apart) until the ring exists.
        _ = try await waitFor(every: .seconds(2)) {
            attached = try await service.attach(params, wantsRing: true)
            return attached?.ringName != nil
        }
        let info = try #require(attached, "attach failed")
        let name = try #require(info.ringName, "attach returned no ring: \(info)")
        let ring = try FrameRing(name: name)
        defer { ring.close() }
        var thrown: (any Error)?
        do {
            try await run(udid: udid, client: client, ring: ring, size: (info.width, info.height))
        } catch {
            thrown = error
        }
        try await service.detach(params)
        if let thrown { throw thrown }
    }

    private func run(udid: String, client: SimWorkerClient, ring: FrameRing, size: (width: Int, height: Int)) async throws {
        // Let the first frames settle, then take the baseline.
        try await Task.sleep(for: .seconds(1))
        let before = try await stats(client)
        let touches = TouchTally()
        let swiper = Task { await Self.swipe(client: client, tally: touches) }
        let clock = ContinuousClock()
        let begin = clock.now
        let firstCounter = ring.header.frameCounter
        // The measuring window (a fixed duration, not a wait for anything); only its end counter is reported.
        try await Task.sleep(for: Self.duration)
        let lastCounter = ring.header.frameCounter
        let elapsed = Self.seconds(clock.now - begin)
        swiper.cancel()
        await swiper.value
        let after = try await stats(client)

        func delta(_ key: String) -> Double { (after[key] ?? 0) - (before[key] ?? 0) }
        let samples = delta("samples"), published = delta("published")
        func avgMs(_ key: String, over count: Double) -> Double { count > 0 ? delta(key) / count * 1000 : 0 }
        let counterDelta = Double(lastCounter &- firstCounter)
        let line = String(
            format: "SIMFPS udid=%@ size=%dx%d publishFps=%.1f counterFps=%.1f samples=%d samplePeriodMsAvg=%.2f samplePeriodMsMax=%.2f "
                + "captureMsAvg=%.2f captureMsMax=%.2f lockMsAvg=%.2f packMsAvg=%.2f scaleMsAvg=%.2f publishMsAvg=%.2f publishMsMax=%.2f "
                + "overshootMsAvg=%.2f overshootMsMax=%.2f unchanged=%d heartbeats=%d timeouts=%d busy=%d errors=%d touchesOk=%d touchesFailed=%d firstTouchError=%@",
            udid, size.width, size.height, published / elapsed, counterDelta / elapsed, Int(samples),
            avgMs("samplePeriodSecondsTotal", over: delta("samplePeriodCount")), (after["samplePeriodSecondsMax"] ?? 0) * 1000,
            avgMs("captureSecondsTotal", over: samples), (after["captureSecondsMax"] ?? 0) * 1000,
            avgMs("lockSecondsTotal", over: delta("packCount")), avgMs("packSecondsTotal", over: delta("packCount")),
            avgMs("scaleSecondsTotal", over: samples), avgMs("publishSecondsTotal", over: published),
            (after["publishSecondsMax"] ?? 0) * 1000,
            avgMs("sleepOvershootSecondsTotal", over: delta("sleepOvershootCount")), (after["sleepOvershootSecondsMax"] ?? 0) * 1000,
            Int(delta("unchanged")), Int(delta("heartbeats")), Int(delta("timeouts")), Int(delta("busy")), Int(delta("errors")),
            touches.ok, touches.failed, touches.firstError ?? "none"
        )
        print(line)
        print("SIMDAMAGE udid=\(udid) damageWakes=\(Int(delta("damageWakes"))) damageFallback=\(Int(after["damageFallback"] ?? 0)) damageWakesPerSecond=\(String(format: "%.1f", delta("damageWakes") / elapsed))")
        let busy = (delta("captureSecondsTotal") + delta("publishSecondsTotal")) / elapsed * 100
        print(String(format: "SIMRATE udid=%@ touchHz=%d touchesPerSecond=%.1f touchMsAvg=%.2f touchMsMax=%.2f damageEventsPerSecond=%.1f pumpBusyPercent=%.1f",
                     udid, Self.touchHz, Double(touches.ok + touches.failed) / elapsed, touches.latencyMs.avg, touches.latencyMs.max,
                     delta("damageEvents") / elapsed, busy))
        #expect(published > 0, "the ring published nothing in \(elapsed) s: \(after)")
    }

    private func stats(_ client: SimWorkerClient) async throws -> [String: Double] {
        let reply = try await client.send(SimWorkerRequest(op: "ringStats", args: [:]))
        try #require(reply.ok, "ringStats: \(reply.message ?? "")")
        return (reply.result ?? [:]).compactMapValues { Double($0) }
    }

    /// Diagonal drags across the screen until cancelled (a home screen pages with the finger, a list scrolls: the picture
    /// changes every step): down, 30 moves 1/60 s apart (absolute deadlines), up, then back the other way. The
    /// parameter below is the swept x (y follows it). Always lifts the finger.
    /// Touch move rate (`PERCOLATOR_SIM_TOUCH_HZ`, 1…240, default 60).
    private static var touchHz: Int {
        let value = ProcessInfo.processInfo.environment["PERCOLATOR_SIM_TOUCH_HZ"].flatMap(Int.init) ?? 60
        return min(240, max(2, value))
    }

    private static func swipe(client: SimWorkerClient, tally: TouchTally) async {
        let touchHz = Self.touchHz
        var downwards = false
        while !Task.isCancelled {
            let from = downwards ? 0.2 : 0.8, to = downwards ? 0.8 : 0.2
            func send(_ phase: String, _ y: Double) async {
                do {
                    let sent = ContinuousClock.now
                    let reply = try await client.send(SimWorkerRequest(
                        op: "touch", args: ["phase": phase, "x": String(format: "%.4f", y), "y": String(format: "%.4f", 0.35 + y * 0.4), "pointer": "0"]
                    ))
                    tally.latency(ContinuousClock.now - sent)
                    tally.record(reply.ok ? nil : (reply.message ?? "not ok"))
                } catch is CancellationError {
                    return
                } catch {
                    tally.record("\(error)")
                }
            }
            await send("down", from)
            // Each sweep lasts 0.5 s: 30 moves at 60 Hz, 60 at 120 Hz (`PERCOLATOR_SIM_TOUCH_HZ`).
            let steps = touchHz / 2
            let period = Duration.nanoseconds(1_000_000_000 / Int64(touchHz))
            // One move per period on absolute deadlines (a relative sleep after each send added the send's own time and
            // the wake lateness to every step, driving the guest slower than the pump samples).
            let clock = ContinuousClock()
            var deadline = clock.now
            // Pacing (the touch rate under test), not a wait for anything: a move that ran more than half a period late
            // restarts the schedule from now.
            var step = 1
            while step <= steps, !Task.isCancelled {
                await send("move", from + (to - from) * Double(step) / Double(steps))
                let next = deadline + period
                deadline = next < clock.now - period / 2 ? clock.now : next
                do { try await clock.sleep(until: deadline) } catch { break }
                step += 1
            }
            await send("up", to)
            downwards.toggle()
        }
        // Cancelled sends throw at once: lift the finger from outside the cancelled task.
        await Task.detached {
            _ = try? await client.send(SimWorkerRequest(op: "touch", args: ["phase": "up", "x": "0.5", "y": "0.5", "pointer": "0"]))
        }.value
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

private final class TouchTally: @unchecked Sendable {
    private let lock = NSLock()
    private var okCount = 0, failCount = 0
    private var first: String?

    private var latencyTotal: Duration = .zero, latencyMax: Duration = .zero, latencyCount = 0

    var ok: Int { lock.withLock { okCount } }
    /// Mean and max touch op round trip, ms.
    var latencyMs: (avg: Double, max: Double) {
        lock.withLock {
            func ms(_ value: Duration) -> Double {
                Double(value.components.seconds) * 1000 + Double(value.components.attoseconds) / 1e15
            }
            return (latencyCount > 0 ? ms(latencyTotal) / Double(latencyCount) : 0, ms(latencyMax))
        }
    }

    func latency(_ value: Duration) {
        lock.withLock {
            latencyTotal += value
            latencyMax = max(latencyMax, value)
            latencyCount += 1
        }
    }
    var failed: Int { lock.withLock { failCount } }
    var firstError: String? { lock.withLock { first.map { $0.replacingOccurrences(of: " ", with: "_") } } }

    func record(_ error: String?) {
        lock.withLock {
            if let error {
                failCount += 1
                if first == nil { first = error }
            } else {
                okCount += 1
            }
        }
    }
}
