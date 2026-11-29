import Darwin
import Foundation
import Slots
import Testing

/// `xcslot run`/`shim` simulator isolation (#1016) end to end: `SimEnsureCLITests`' fake `xcrun`, a fake `xcodebuild`
/// that echoes its destinations, and a temp CoreSimulator devices root.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SimIsolationCLITests {
    static let privateName = "xcslot-app-wt-1-iPhone 17"
    static let destination = "platform=iOS Simulator,name=iPhone 17"

    struct Fixture {
        let sim: SimEnsureCLITests.Fixture
        let devices: URL

        init(simulators: String = "{}") throws {
            sim = try SimEnsureCLITests.Fixture(devices: simulators)
            devices = try sim.box.makeDir("devices")
        }

        var box: CLISandbox { sim.box }

        var environment: [String: String] {
            [
                "XCSLOT_XCRUN": SimEnsureCLITests.fakeXcrun, "FAKE_SIM_DIR": sim.sims.path,
                "XCSLOT_CHECKOUT": sim.worktree.path, "XCSLOT_CHECKOUT_LABEL": "app-wt-1",
                "XCSLOT_SIM_DEVICES_ROOT": devices.path,
            ]
        }

        /// The script prints its argv (after the script itself) and `XCSLOT_DEVICES`, then exits `status`.
        func command(_ destination: String = SimIsolationCLITests.destination, status: Int = 0) throws -> [String] {
            [try box.fakeXcodebuild(), "-c", #"echo "args=$0 $1 $2"; echo "leased=$XCSLOT_DEVICES"; exit \#(status)"#,
             "test", "-destination", destination]
        }

        func run(
            _ command: [String], env extra: [String: String] = [:], removing: [String] = []
        ) async throws -> (status: Int32?, job: CLIJob) {
            var env = environment.merging(extra) { $1 }
            for key in removing { env[key] = nil }
            return try await box.run(["run", "--"] + command, env: env)
        }

        func addDevicePlist(_ udid: String) throws {
            let dir = devices.appending(path: udid)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: dir.appending(path: "device.plist"))
        }
    }

    @Test func createsThePrivateSimulatorRewritesTheArgvAndLeasesIt() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(fixture.command())
        #expect(result.status == 0)
        #expect(result.job.stdout == "args=test -destination platform=iOS Simulator,id=NEW-UDID\nleased=NEW-UDID\n")
        #expect(result.job.stderr == "xcslot: name=iPhone 17 -> id=NEW-UDID (\(Self.privateName))\n")
        #expect(fixture.sim.calls == ["simctl list -j", "simctl create \(Self.privateName) type-17 rt-27"])
        let entry = try #require(try fixture.sim.registry().first)
        #expect(entry.udid == "NEW-UDID" && entry.worktree == fixture.sim.worktree.path)
        #expect(entry.name == Self.privateName && entry.lastUsed != nil)
    }

    /// ADR 0030: a Percolator daemon's launches name their home's simulators.
    @Test func thePrefixFromTheEnvironmentNamesThePrivateSimulator() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(fixture.command(), env: ["XCSLOT_SIM_PREFIX": "ptr-dev-"])
        #expect(result.status == 0)
        #expect(fixture.sim.calls == ["simctl list -j", "simctl create ptr-dev-app-wt-1-iPhone 17 type-17 rt-27"])
        #expect(try fixture.sim.registry().first?.name == "ptr-dev-app-wt-1-iPhone 17")
    }

    @Test func aRegisteredSimulatorWithItsPlistNeedsNoSimctl() async throws {
        let fixture = try Fixture()
        let old = Date(timeIntervalSince1970: 1_000_000)
        try fixture.box.store.sims.register(
            udid: "KNOWN", worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: "rt-27", now: old)
        try fixture.addDevicePlist("KNOWN")
        let result = try await fixture.run(fixture.command(), env: ["DEVELOPER_DIR": try xcode("27.2", fixture)])
        #expect(result.status == 0)
        #expect(result.job.stdout.contains("id=KNOWN\n"))
        #expect(fixture.sim.calls.isEmpty)
        #expect(try #require(try fixture.sim.registry().first?.lastUsed) > old)
    }

    func xcode(_ ios: String, _ fixture: Fixture) throws -> String {
        try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-\(ios)", ios: ios).path
    }

    /// #1065: one registered sim per runtime: the newest the active Xcode runs, still without `simctl`.
    @Test func theFastPathTakesTheNewestRegisteredRuntimeTheXcodeRuns() async throws {
        let fixture = try Fixture()
        for (udid, runtime) in [("ON-26", "rt-26"), ("ON-27", "rt-27")] {
            try fixture.box.store.sims.register(udid: udid, worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: runtime)
            try fixture.addDevicePlist(udid)
        }
        let newer = try await fixture.run(fixture.command(), env: ["DEVELOPER_DIR": try xcode("27.2", fixture)])
        #expect(newer.job.stdout.contains("id=ON-27\n"))
        let older = try await fixture.run(fixture.command(), env: ["DEVELOPER_DIR": try xcode("26.4", fixture)])
        #expect(older.job.stdout.contains("id=ON-26\n"))
        #expect(fixture.sim.calls.isEmpty)
    }

    /// As ensure (`privatePlan`): the checkout's plain-named sim before its suffixed one, whatever their runtimes.
    @Test func theFastPathTakesThePlainNameBeforeTheSuffixedOne() async throws {
        let fixture = try Fixture()
        let suffixed = SimDestination.privateNames(
            prefix: "xcslot-", label: "app-wt-1", name: "iPhone 17", worktree: fixture.sim.worktree.path)[1]
        try fixture.box.store.sims.register(udid: "PLAIN", worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: "rt-26")
        try fixture.box.store.sims.register(udid: "SUFFIXED", worktree: fixture.sim.worktree.path, name: suffixed, runtime: "rt-27")
        try fixture.addDevicePlist("PLAIN")
        try fixture.addDevicePlist("SUFFIXED")
        let result = try await fixture.run(fixture.command(), env: ["DEVELOPER_DIR": try xcode("27.2", fixture)])
        #expect(result.job.stdout.contains("id=PLAIN\n"))
        #expect(fixture.sim.calls.isEmpty)
    }

    /// The only registered sim is on a runtime the Xcode can't run: never taken on sight.
    @Test func theFastPathSkipsASimOnARuntimeTheXcodeCannotRun() async throws {
        let fixture = try Fixture()
        try fixture.box.store.sims.register(udid: "ON-27", worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: "rt-27")
        try fixture.addDevicePlist("ON-27")
        let result = try await fixture.run(fixture.command(), env: ["DEVELOPER_DIR": try xcode("26.4", fixture)])
        #expect(!result.job.stdout.contains("id=ON-27"))
        #expect(fixture.sim.calls.first == "simctl list -j")
    }

    /// `xcslot run -- xcodebuild test` from a checkout with `.xcode-version`: the nested shim builds with that Xcode,
    /// so the rewrite picks for it, not for `xcode-select`'s.
    @Test func theRunsCheckoutXcodeVersionPicksTheRuntime() async throws {
        let fixture = try Fixture()
        let apps = try fixture.box.makeDir("apps")
        _ = try XcodeFixtures(dir: fixture.box.dir).app("Xcode-26.app", folder: "apps", version: "26.4", build: "26E100")
        _ = try SimRuntimeSupportTests.makeXcode(in: apps, "Xcode-26", ios: "26.4")
        _ = try fixture.box.makeDir("wt/.git")
        try "26.4\n".write(to: fixture.sim.worktree.appending(path: ".xcode-version"), atomically: true, encoding: .utf8)
        try fixture.box.store.sims.register(udid: "ON-27", worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: "rt-27")
        try fixture.addDevicePlist("ON-27")
        let result = try await fixture.box.run(
            ["run", "--"] + fixture.command(), cwd: fixture.sim.worktree,
            env: fixture.environment.merging(["XCSLOT_XCODE_DIRS": apps.path, "DEVELOPER_DIR": ""]) { $1 })
        #expect(!result.job.stdout.contains("id=ON-27"), "\(result.job.stdout)")
        #expect(fixture.sim.calls.first == "simctl list -j")
    }

    /// An entry from before #1065 asks `simctl` once, which records its runtime; the next run takes the fast path.
    @Test func anEntryWithoutARuntimeAsksSimctlOnceAndRecordsIt() async throws {
        let fixture = try Fixture(simulators: #"{"rt-27":[{"name":"\#(Self.privateName)","udid":"OLD","isAvailable":true}]}"#)
        try fixture.box.store.sims.register(udid: "OLD", worktree: fixture.sim.worktree.path, name: Self.privateName)
        try fixture.addDevicePlist("OLD")
        let env = ["DEVELOPER_DIR": try xcode("27.2", fixture)]
        let first = try await fixture.run(fixture.command(), env: env)
        #expect(first.job.stdout.contains("id=OLD\n"))
        #expect(fixture.sim.calls == ["simctl list -j"])
        #expect(try fixture.sim.registry().first?.runtime == "rt-27")
        let second = try await fixture.run(fixture.command(), env: env)
        #expect(second.job.stdout.contains("id=OLD\n"))
        #expect(fixture.sim.calls == ["simctl list -j"])
    }

    @Test func anEntryWithoutItsPlistGoesThroughEnsure() async throws {
        let fixture = try Fixture()
        try fixture.box.store.sims.register(udid: "GONE", worktree: fixture.sim.worktree.path, name: Self.privateName)
        let result = try await fixture.run(fixture.command())
        #expect(result.job.stdout.contains("id=NEW-UDID\n"))
        #expect(fixture.sim.calls.first == "simctl list -j")
    }

    /// `OS=` runs leave one simulator per runtime under the name: `simctl` says which is newest.
    @Test func severalSimulatorsOfTheNameGoThroughEnsureForTheNewestRuntime() async throws {
        let fixture = try Fixture(simulators: #"""
            {"rt-26":[{"name":"\#(Self.privateName)","udid":"ON-26","isAvailable":true}],
             "rt-27":[{"name":"\#(Self.privateName)","udid":"ON-27","isAvailable":true}]}
            """#)
        for udid in ["ON-26", "ON-27"] {
            try fixture.box.store.sims.register(udid: udid, worktree: fixture.sim.worktree.path, name: Self.privateName)
            try fixture.addDevicePlist(udid)
        }
        let result = try await fixture.run(fixture.command())
        #expect(result.job.stdout.contains("id=ON-27\n"))
        #expect(fixture.sim.calls == ["simctl list -j"])
    }

    @Test func anOSSpecAlwaysAsksSimctlAndAnExistingSimulatorIsReused() async throws {
        let fixture = try Fixture(simulators: #"{"rt-27":[{"name":"\#(Self.privateName)","udid":"OLD","isAvailable":true}]}"#)
        try fixture.box.store.sims.register(udid: "OLD", worktree: fixture.sim.worktree.path, name: Self.privateName,
                                            now: Date(timeIntervalSince1970: 1_000_000))
        try fixture.addDevicePlist("OLD")
        let result = try await fixture.run(fixture.command(Self.destination + ",OS=27.0"))
        #expect(result.job.stdout.contains("id=OLD\n"))
        #expect(fixture.sim.calls == ["simctl list -j"])
        #expect(try #require(try fixture.sim.registry().first?.lastUsed).timeIntervalSinceNow > -60)
    }

    @Test(arguments: [
        ("platform=iOS Simulator,name=My Phone", "'My Phone' is not a device type"),
        ("platform=iOS Simulator,name=iPhone 17,OS=12.0", "no available simulator runtime matches '12.0'"),
    ])
    func whatCannotBeIsolatedRunsUntouchedWithANote(destination: String, why: String) async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(fixture.command(destination, status: 7))
        #expect(result.status == 7)
        #expect(result.job.stdout == "args=test -destination \(destination)\nleased=\n")
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: \(why)\n")
        #expect(fixture.sim.calls == ["simctl list -j"])
    }

    @Test func aSimctlFailureFailsOpen() async throws {
        let fixture = try Fixture()
        FileManager.default.createFile(atPath: fixture.sim.sims.appending(path: "create-fails").path, contents: nil)
        let result = try await fixture.run(fixture.command(status: 3))
        #expect(result.status == 3)
        #expect(result.job.stdout.hasPrefix("args=test -destination \(Self.destination)\n"))
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: xcrun simctl create failed (simctl create exploded)\n")
        #expect(try fixture.sim.registry().isEmpty)
    }

    @Test func aHungSimctlIsKilledAndFailsOpen() async throws {
        let fixture = try Fixture()
        FileManager.default.createFile(atPath: fixture.sim.sims.appending(path: "list-hangs").path, contents: nil)
        let result = try await fixture.run(fixture.command(), env: ["XCSLOT_SIMCTL_TIMEOUT": "1"])
        #expect(result.status == 0)
        #expect(result.job.stdout.hasPrefix("args=test -destination \(Self.destination)\n"))
        #expect(result.job.stderr.contains("xcslot: simulator isolation skipped: xcrun simctl list failed (timed out after 1s)"))
    }

    @Test func aHeldEnsureLockIsGivenUpOn() async throws {
        let fixture = try Fixture()
        let root = fixture.box.home.appending(path: "v1")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = open(root.appending(path: SimEnsure.lockName(for: Self.privateName)).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
        defer { close(fd) }
        let result = try await fixture.run(fixture.command(), env: ["XCSLOT_SIM_ENSURE_WAIT": "1"])
        #expect(result.status == 0)
        #expect(result.job.stdout.hasPrefix("args=test -destination \(Self.destination)\n"))
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: gave up after 1s waiting for another "
            + "'sim ensure' of \(Self.privateName)\n")
        #expect(fixture.sim.calls.isEmpty)
    }

    @Test func aHeldSuffixedNameLockIsTheOneNamed() async throws {
        let fixture = try Fixture()
        let root = fixture.box.home.appending(path: "v1")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suffixed = SimDestination.privateNames(prefix: "xcslot-", label: "app-wt-1", name: "iPhone 17", worktree: fixture.sim.worktree.path)[1]
        let fd = open(root.appending(path: SimEnsure.lockName(for: suffixed)).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
        defer { close(fd) }
        let result = try await fixture.run(fixture.command(), env: ["XCSLOT_SIM_ENSURE_WAIT": "1"])
        #expect(result.job.stderr == "xcslot: simulator isolation skipped: gave up after 1s waiting for another "
            + "'sim ensure' of \(suffixed)\n")
        #expect(fixture.sim.calls.isEmpty)
    }

    @Test func anUnusableStoreStillIsolates() async throws {
        let fixture = try Fixture()
        // XCSLOT_HOME is a regular file: no lock, no registry.
        let file = fixture.box.dir.appending(path: "not-a-dir")
        try Data().write(to: file)
        let result = try await fixture.run(fixture.command(), env: ["XCSLOT_HOME": file.path])
        #expect(result.status == 0)
        #expect(result.job.stdout.hasPrefix("args=test -destination platform=iOS Simulator,id=NEW-UDID\n"))
        #expect(result.job.stderr.contains("could not register \(Self.privateName) (NEW-UDID)"))
        #expect(result.job.stderr.contains("xcslot: name=iPhone 17 -> id=NEW-UDID"))
    }

    /// Two checkouts with one label (Debug and Release pools, same-named clones): the second gets a suffixed name (#1028).
    @Test func aNameTakenByAnotherLiveCheckoutGetsItsOwnSuffixedSimulator() async throws {
        let fixture = try Fixture(simulators: #"{"rt-27":[{"name":"\#(Self.privateName)","udid":"THEIRS","isAvailable":true}]}"#)
        try fixture.box.store.sims.register(udid: "THEIRS", worktree: "/", name: Self.privateName)
        try fixture.addDevicePlist("THEIRS")
        let result = try await fixture.run(fixture.command())
        #expect(result.job.stdout.contains("id=NEW-UDID\n"))
        let entry = try #require(try fixture.sim.registry().first { $0.udid == "NEW-UDID" })
        let name = try #require(entry.name)
        #expect(entry.worktree == fixture.sim.worktree.path)
        #expect(name.wholeMatch(of: /xcslot-app-wt-1-iPhone 17-[0-9a-f]{6}/) != nil, "\(name)")
        #expect(fixture.sim.calls == ["simctl list -j", "simctl create \(name) type-17 rt-27"])
        #expect(result.job.stderr == "xcslot: name=iPhone 17 -> id=NEW-UDID (\(name))\n")
        // The next run reuses it without `simctl`.
        try fixture.addDevicePlist("NEW-UDID")
        let again = try await fixture.run(fixture.command())
        #expect(again.job.stdout.contains("id=NEW-UDID\n"))
        #expect(fixture.sim.calls.count == 2)
    }

    /// A registered private simulator the fast path takes, listed under `runtime` (the catalog has `rt-27` only).
    private func known(on runtime: String) throws -> Fixture {
        let fixture = try Fixture(simulators: #"{"\#(runtime)":[{"name":"\#(Self.privateName)","udid":"KNOWN","isAvailable":false}]}"#)
        try fixture.box.store.sims.register(udid: "KNOWN", worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: runtime)
        try fixture.addDevicePlist("KNOWN")
        return fixture
    }

    /// Queued; nested (unqueued, leased); nested with the device already held (nothing to lease) (#1030).
    static let runPaths: [[String: String]] = [
        [:],
        ["XCSLOT_HELD": "xcode", "XCSLOT_TICKET": "xcode:1"],
        ["XCSLOT_HELD": "xcode", "XCSLOT_TICKET": "xcode:1", "XCSLOT_DEVICES": "KNOWN"],
    ]

    @Test(arguments: runPaths)
    func afterAFailedRunOnARemovedRuntimeTheNextRunCreatesANewSimulator(path: [String: String]) async throws {
        let fixture = try known(on: "rt-26")
        let failed = try await fixture.run(fixture.command(status: 70), env: path)
        #expect(failed.status == 70)
        #expect(failed.job.stdout.contains("id=KNOWN\n"))
        #expect(failed.job.stderr.hasSuffix("xcslot: the runtime of \(Self.privateName) (KNOWN) is not available; "
            + "the next run won't reuse it\n"), "\(failed.job.stderr)")
        #expect(fixture.sim.calls == ["simctl list -j"])

        let next = try await fixture.run(fixture.command(), env: path)
        #expect(next.status == 0)
        #expect(next.job.stdout.contains("id=NEW-UDID\n"))
        #expect(fixture.sim.calls == ["simctl list -j", "simctl list -j", "simctl create \(Self.privateName) type-17 rt-27"])
        // The old one is kept (never deleted), and the new one takes the fast path.
        #expect(try fixture.sim.registry().map(\.udid).sorted() == ["KNOWN", "NEW-UDID"])
        try fixture.addDevicePlist("NEW-UDID")
        let third = try await fixture.run(fixture.command(), env: path)
        #expect(third.job.stdout.contains("id=NEW-UDID\n"))
        #expect(fixture.sim.calls.count == 3)
    }

    @Test func aFailedRunOnAnInstalledRuntimeKeepsTheSimulator() async throws {
        let fixture = try known(on: "rt-27")
        let failed = try await fixture.run(fixture.command(status: 65))
        #expect(failed.status == 65)
        #expect(!failed.job.stderr.contains("is not available"))
        let next = try await fixture.run(fixture.command())
        #expect(next.job.stdout.contains("id=KNOWN\n"))
        #expect(fixture.sim.calls == ["simctl list -j"])
    }

    /// The runtime came back (another Xcode, an image still mounting): the kept simulator is used again.
    @Test func aKeptSimulatorWhoseRuntimeIsBackIsReusedAndTakesTheFastPathAgain() async throws {
        let fixture = try known(on: "rt-26")
        _ = try await fixture.run(fixture.command(status: 70))
        try Data("""
            {"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],
             "runtimes":[{"platform":"iOS","isAvailable":true,"version":"26.0","name":"iOS 26.0","identifier":"rt-26","supportedDeviceTypes":[{"identifier":"type-17"}]}],
             "devices":{"rt-26":[{"name":"\(Self.privateName)","udid":"KNOWN","isAvailable":true}]}}
            """.utf8).write(to: fixture.sim.sims.appending(path: "list.json"))
        let back = try await fixture.run(fixture.command())
        #expect(back.job.stdout.contains("id=KNOWN\n"))
        #expect(fixture.sim.calls == ["simctl list -j", "simctl list -j"])
        let again = try await fixture.run(fixture.command())
        #expect(again.job.stdout.contains("id=KNOWN\n"))
        #expect(fixture.sim.calls.count == 2)
    }

    @Test func aRunEndedByASignalChecksNothing() async throws {
        let fixture = try known(on: "rt-26")
        var command = try fixture.command()
        command[2] = "kill -TERM $$"
        let result = try await fixture.run(command)
        #expect(result.status == 143)
        #expect(fixture.sim.calls.isEmpty)
    }

    @Test func aFailingSimctlAfterTheRunKeepsItsExitAndTheSimulator() async throws {
        let fixture = try known(on: "rt-26")
        try FileManager.default.removeItem(at: fixture.sim.sims.appending(path: "list.json"))
        let failed = try await fixture.run(fixture.command(status: 70))
        #expect(failed.status == 70)
        let next = try await fixture.run(fixture.command())
        #expect(next.job.stdout.contains("id=KNOWN\n"))
    }

    /// The relay is gone by the check: a signal ends `xcslot` instead of waiting out a hung `simctl`.
    @Test(arguments: runPaths)
    func aSignalEndsAHungCheck(path: [String: String]) async throws {
        let fixture = try known(on: "rt-26")
        FileManager.default.createFile(atPath: fixture.sim.sims.appending(path: "list-hangs").path, contents: nil)
        let job = try fixture.box.launch(
            ["run", "--"] + fixture.command(status: 70), env: fixture.environment.merging(path) { $1 })
        #expect(await waitFor { !fixture.sim.calls.isEmpty })
        job.signal(SIGTERM)
        #expect(await job.wait() == 128 + SIGTERM)
    }

    @Test func aHeldRegistryLockNeverHoldsTheExit() async throws {
        let fixture = try known(on: "rt-26")
        let go = fixture.box.dir.appending(path: "go-run").path
        var command = try fixture.command()
        command[2] = "echo started; while [ ! -e '\(go)' ]; do sleep 0.05; done; exit 70"
        let job = try fixture.box.launch(["run", "--"] + command, env: fixture.environment)
        #expect(await waitFor { job.stdout.contains("started") })
        // Taken after the run's own registry write.
        let fd = open(fixture.box.home.appending(path: "v1/.sims.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
        defer { close(fd) }
        fixture.box.go("run")
        #expect(await job.wait() == 70)
        #expect(try fixture.sim.registry().first?.runtimeMissing == nil)
        #expect(!job.stderr.contains("is not available"))
    }

    @Test(arguments: [(["XCSLOT_SIM_ISOLATION": "0"], [String]()), ([:], ["XCSLOT_CHECKOUT"])])
    func offOrWithoutACheckoutNothingHappens(extra: [String: String], removing: [String]) async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(fixture.command(), env: extra, removing: removing)
        #expect(result.status == 0)
        #expect(result.job.stdout == "args=test -destination \(Self.destination)\nleased=\n")
        #expect(result.job.stderr.isEmpty)
        #expect(fixture.sim.calls.isEmpty)
    }

    /// #1011: outside Percolator the run's git checkout is the checkout.
    @Test func withoutTheVariableTheGitCheckoutIsIsolated() async throws {
        let fixture = try Fixture()
        let worktree = fixture.sim.worktree
        try FileManager.default.createDirectory(at: worktree.appending(path: ".git"), withIntermediateDirectories: true)
        let nested = worktree.appending(path: "App")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        var env = fixture.environment
        env["XCSLOT_CHECKOUT"] = nil
        env["XCSLOT_CHECKOUT_LABEL"] = nil
        let job = try fixture.box.launch(["run", "--"] + fixture.command(), cwd: nested, env: env)
        #expect(await job.wait() == 0, "\(job.stderr)")
        #expect(job.stdout.contains("id=NEW-UDID\n"), "\(job.stdout)")
        let name = "xcslot-\(worktree.lastPathComponent)-iPhone 17"
        #expect(fixture.sim.calls == ["simctl list -j", "simctl create \(name) type-17 rt-27"])
        #expect(try fixture.sim.registry().first?.worktree == worktree.path)
    }

    @Test func theShimRewritesToo() async throws {
        let fixture = try Fixture()
        _ = try fixture.box.fakeXcodebuild()
        let command = try fixture.command()
        let result = try await fixture.box.run(
            ["shim", "xcodebuild", "--"] + command.dropFirst(),
            env: fixture.environment.merging(["PATH": "\(fixture.box.dir.path)/bin:/usr/bin:/bin"]) { $1 })
        #expect(result.status == 0)
        // Split (#1011): rewritten once, before both steps, so the build and the tests use the same simulator.
        let rewritten = "-destination platform=iOS Simulator,id=NEW-UDID"
        #expect(result.job.stdout.contains("args=\(rewritten) build-for-testing\n"), "\(result.job.stdout)")
        #expect(result.job.stdout.contains("args=\(rewritten) test-without-building\nleased=NEW-UDID\n"), "\(result.job.stdout)")
        #expect(result.job.stderr.components(separatedBy: "xcslot: name=iPhone 17 -> id=NEW-UDID").count == 2, "\(result.job.stderr)")
        #expect(fixture.sim.calls == ["simctl list -j", "simctl create \(Self.privateName) type-17 rt-27"])
    }

    /// A failed split test step still checks the simulator it reused without `simctl` (#1030).
    @Test func aFailedSplitTestStepChecksTheReusedSimulator() async throws {
        let fixture = try Fixture()
        try fixture.box.store.sims.register(
            udid: "KNOWN", worktree: fixture.sim.worktree.path, name: Self.privateName, runtime: "rt-27", now: Date())
        try fixture.addDevicePlist("KNOWN")
        _ = try fixture.box.fakeXcodebuild()
        // `$2` = the step's action (`$0 $1` = the destination).
        let script = #"[ "$2" = test-without-building ] && exit 65; exit 0"#
        let result = try await fixture.box.run(
            ["shim", "xcodebuild", "--", "-c", script, "test", "-destination", Self.destination],
            env: fixture.environment.merging([
                "PATH": "\(fixture.box.dir.path)/bin:/usr/bin:/bin", "DEVELOPER_DIR": try xcode("27.2", fixture),
            ]) { $1 })
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.sim.calls == ["simctl list -j"], "\(fixture.sim.calls)")
    }
}
