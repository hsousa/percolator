import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Opt-in (`PERCOLATOR_REAL_SIMULATOR=1`, same gate as `RealSimulatorTests`): measured cold vs warm attach (#352) with the
/// real `SimulatorService` and the real `percolator-sim-worker` against a throwaway simulator this test creates, boots, then
/// shuts down and deletes (also on failure). Time to first frame = `attach` call to the `ringStart` reply. Prints the table.
@Suite(.serialized, .videoToolboxExclusive, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_SIMULATOR"] == "1"), .timeLimit(.minutes(5)))
struct RealSimulatorWarmTests {
    private let simctl = ProcessSimctlRunner(deadline: .seconds(240))
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let runs = 3
    private let away: Duration = .seconds(3)

    @Test func coldVersusWarmAttachTime() async throws {
        try await withDevice { udid, executable in
            let warm = try await measure(udid: udid, executable: executable, warmGrace: SimulatorService.warmGrace)
            let cold = try await measure(udid: udid, executable: executable, warmGrace: .zero)
            print("""

            === #352 real-simulator attach -> ringStart reply (ms), release + \(away) away + re-attach ===
            | run | cold first | warm re-attach (45 s grace) | zero grace re-attach |
            |-----|------------|-----------------------------|----------------------|
            \((0..<runs).map { "| \($0 + 1) | \(warm.first[$0]) | \(warm.second[$0]) | \(cold.second[$0]) |" }.joined(separator: "\n"))
            | median | \(Self.median(warm.first)) | \(Self.median(warm.second)) | \(Self.median(cold.second)) |
            spawns: warm case \(warm.spawns) (expect \(runs)), zero-grace case \(cold.spawns) (expect \(runs * 2))
            ===
            """)
            #expect(warm.spawns == runs, "warm re-attach must reuse the worker")
            #expect(cold.spawns == runs * 2)
            #expect(Self.median(warm.second) < Self.median(warm.first), "warm \(warm.second) vs cold \(warm.first)")
        }
    }

    @Test func noWorkerProcessRemainsAfterGraceExpiry() async throws {
        try await withDevice { udid, executable in
            let spawns = Counter()
            let service = Self.service(simctl: simctl, executable: executable, spawns: spawns, warmGrace: .seconds(2))
            let params = SimulatorDeviceParams(sessionID: session, udid: udid)
            let holder = UUID()
            _ = try await service.attach(params, holder: holder, wantsRing: true)
            #expect(Self.workerCount(udid) == 1)
            try await service.release(params, holder: holder)
            #expect(await service.isWarm(udid: udid))
            #expect(Self.workerCount(udid) == 1, "warm worker stays alive within the grace")
            await service.warmGraceTask(udid: udid)?.value
            #expect(!(await service.isWarm(udid: udid)))
            #expect(await service.workerStatus(udid: udid) == nil)
            var left = Self.workerCount(udid)
            for _ in 0..<20 where left > 0 {
                try await Task.sleep(for: .milliseconds(250))
                left = Self.workerCount(udid)
            }
            #expect(left == 0, "worker processes left after grace expiry: \(left)")
            await service.shutdownAll()
        }
    }

    /// Attach/release/wait/re-attach `runs` times on a fresh service. `first` = cold attach ms, `second` = re-attach ms.
    private func measure(udid: String, executable: URL, warmGrace: Duration) async throws
        -> (first: [Int], second: [Int], spawns: Int) {
        let spawns = Counter()
        let service = Self.service(simctl: simctl, executable: executable, spawns: spawns, warmGrace: warmGrace)
        let params = SimulatorDeviceParams(sessionID: session, udid: udid)
        let holder = UUID()
        var first: [Int] = [], second: [Int] = []
        for _ in 0..<runs {
            first.append(try await time(service, params, holder))
            try await service.release(params, holder: holder)
            try await Task.sleep(for: away)
            second.append(try await time(service, params, holder))
            try await service.release(params, holder: holder)
            // Fully stop before the next run so each run starts cold.
            try await service.detach(params)
        }
        await service.shutdownAll()
        return (first, second, spawns.value)
    }

    private func time(_ service: SimulatorService, _ params: SimulatorDeviceParams, _ holder: UUID) async throws -> Int {
        let clock = ContinuousClock()
        let start = clock.now
        let attached = try await service.attach(params, holder: holder, wantsRing: true, startsRing: true)
        let elapsed = clock.now - start
        try #require(attached.ringName != nil, "no ring: \(attached)")
        let parts = elapsed.components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }

    private static func service(simctl: ProcessSimctlRunner, executable: URL, spawns: Counter, warmGrace: Duration) -> SimulatorService {
        SimulatorService(simctl: simctl, workerFactory: { udid in
            spawns.increment()
            return SimWorkerClient(executable: executable, udid: udid)
        }, attachments: RecordingAttacher(), warmGrace: warmGrace)
    }

    private static func median(_ values: [Int]) -> Int { values.sorted()[values.count / 2] }

    /// Live `percolator-sim-worker <udid>` processes (the worker's only argument is the udid).
    private static func workerCount(_ udid: String) -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", "percolator-sim-worker.*\(udid)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return 0 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).count
    }

    /// Creates + boots a throwaway device, runs `body`, always shuts down and deletes it (detached: survives a tripped time limit).
    private func withDevice(_ body: (String, URL) async throws -> Void) async throws {
        let executable = try #require(BundledExecutable.locate("percolator-sim-worker"), "percolator-sim-worker isn't built")
        let udid = try await RealSimulatorTests().createDevice()
        var thrown: (any Error)?
        do {
            _ = try await simctl.run(["boot", udid])
            _ = try await simctl.run(["bootstatus", udid, "-b"])
            try await body(udid, executable)
        } catch {
            thrown = error
        }
        let simctl = simctl
        await Task.detached {
            _ = try? await simctl.run(["shutdown", udid])
            _ = try? await simctl.run(["delete", udid])
        }.value
        if let thrown { throw thrown }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
