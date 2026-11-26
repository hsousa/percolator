import Foundation
import Slots
import Testing

/// `xcslot shim xcrun -- simctl … booted` (#1020) end to end: the "real" `xcrun` on PATH is a symlink to `/bin/echo`
/// (prints the argv it got) or `/usr/bin/false`; the list comes from `SimEnsureCLITests`' fake (`XCSLOT_XCRUN`).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SimctlBootedCLITests {
    struct Fixture {
        let sim: SimEnsureCLITests.Fixture
        let bin: URL

        /// `states`: one registered private simulator `U<n>` of the checkout per state.
        init(_ states: [String], tool: String = "/bin/echo") throws {
            let devices = states.enumerated().map { #"{"name":"ptr-\#($0)","udid":"U\#($0)","state":"\#($1)"}"# }
            sim = try SimEnsureCLITests.Fixture(devices: #"{"rt-27":[\#(devices.joined(separator: ","))]}"#)
            bin = try sim.box.makeDir("real")
            try FileManager.default.createSymbolicLink(atPath: bin.appending(path: "xcrun").path, withDestinationPath: tool)
            for index in states.indices {
                try sim.box.store.sims.register(
                    udid: "U\(index)", worktree: sim.worktree.path, name: "ptr-\(index)", now: Date(timeIntervalSince1970: 1_000_000))
            }
        }

        func run(
            _ arguments: [String], env extra: [String: String] = [:], removing: [String] = []
        ) async throws -> (status: Int32?, job: CLIJob) {
            var env = [
                "XCSLOT_XCRUN": SimEnsureCLITests.fakeXcrun, "FAKE_SIM_DIR": sim.sims.path,
                "XCSLOT_CHECKOUT": sim.worktree.path, "PATH": "\(bin.path):/usr/bin:/bin",
            ].merging(extra) { $1 }
            for key in removing { env[key] = nil }
            return try await sim.box.run(["shim", "xcrun", "--"] + arguments, env: env)
        }
    }

    @Test func theOneBootedPrivateSimulatorReplacesBooted() async throws {
        let fixture = try Fixture(["Shutdown", "Booted"])
        let result = try await fixture.run(["simctl", "launch", "--console", "booted", "com.example", "booted"])
        #expect(result.status == 0)
        #expect(result.job.stdout == "simctl launch --console U1 com.example booted\n")
        #expect(result.job.stderr == "xcslot: booted -> U1 (ptr-1)\n")
        #expect(fixture.sim.calls == ["simctl list devices -j"])
        let used = try fixture.sim.registry().compactMap { $0.udid == "U1" ? $0.lastUsed : nil }
        #expect(try #require(used.first).timeIntervalSinceNow > -60, "a use postpones the 14-day delete")
    }

    @Test(arguments: [
        ([String](), "no booted simulator of this checkout"),
        (["Shutdown"], "no booted simulator of this checkout"),
        (["Booted", "Booted"], "2 booted simulators of this checkout"),
    ])
    func noneOrSeveralLeaveTheCommand(states: [String], why: String) async throws {
        let fixture = try Fixture(states)
        let result = try await fixture.run(["simctl", "shutdown", "booted"])
        #expect(result.status == 0)
        #expect(result.job.stdout == "simctl shutdown booted\n")
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: \(why)\n")
    }

    @Test func anotherCheckoutsSimulatorDoesNotCount() async throws {
        let fixture = try Fixture(["Booted"])
        let other = try fixture.sim.box.makeDir("other")
        let result = try await fixture.run(["simctl", "boot", "booted"], env: ["XCSLOT_CHECKOUT": other.path])
        #expect(result.job.stdout == "simctl boot booted\n")
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: no booted simulator of this checkout\n")
    }

    @Test func aListFailureFailsOpenWithTheChildsStatus() async throws {
        let fixture = try Fixture(["Booted"], tool: "/usr/bin/false")
        try Data("garbage".utf8).write(to: fixture.sim.sims.appending(path: "list.json"))
        let result = try await fixture.run(["simctl", "boot", "booted"])
        #expect(result.status == 1)
        #expect(result.job.stderr.hasPrefix("xcslot: simulator isolation skipped: xcrun simctl list failed ("))
    }

    @Test func aHungListIsKilledAndFailsOpen() async throws {
        let fixture = try Fixture(["Booted"])
        FileManager.default.createFile(atPath: fixture.sim.sims.appending(path: "list-hangs").path, contents: nil)
        let result = try await fixture.run(["simctl", "boot", "booted"], env: ["XCSLOT_SIMCTL_TIMEOUT": "1"])
        #expect(result.status == 0)
        #expect(result.job.stdout == "simctl boot booted\n")
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: xcrun simctl list failed (timed out after 1s)\n")
    }

    @Test(arguments: [
        (["XCSLOT_SIM_ISOLATION": "0"], [String]()), (["XCSLOT_DISABLE": "1"], []), ([:], ["XCSLOT_CHECKOUT"]),
    ])
    func offOrWithoutACheckoutNothingHappens(extra: [String: String], removing: [String]) async throws {
        let fixture = try Fixture(["Booted"])
        let result = try await fixture.run(["simctl", "boot", "booted"], env: extra, removing: removing)
        #expect(result.status == 0)
        #expect(result.job.stdout == "simctl boot booted\n")
        #expect(result.job.stderr.isEmpty)
        #expect(fixture.sim.calls.isEmpty)
    }

    @Test func aListFilterIsNotADevice() async throws {
        let fixture = try Fixture(["Booted"])
        let result = try await fixture.run(["simctl", "list", "devices", "booted"])
        #expect(result.job.stdout == "simctl list devices booted\n")
        #expect(result.job.stderr.isEmpty)
        #expect(fixture.sim.calls.isEmpty)
    }
}
