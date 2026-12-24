import Darwin
import Foundation
import Slots
import SlotsClient
import Testing

/// Slimming end to end (ADR 0045, #1321): `sim ensure --json`, `sim services --json` and an isolated `xcslot run` over
/// `SimAPICLITests`' fake `xcrun`, with the sandbox's `devices/` (`device.plist` states) and `launchd/` (the
/// `disabled.plist` folders) standing in for CoreSimulator's.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SimServicesCLITests {
    static let udid = "AB12CD34-0000-4000-8000-000000000001"
    static let other = "AB12CD34-0000-4000-8000-000000000002"

    struct Fixture {
        let api: SimAPICLITests.Fixture
        var box: CLISandbox { api.box }

        init(runtimeRoot: String? = nil) throws {
            api = try SimAPICLITests.Fixture()
            try api.touch("new-udid", SimServicesCLITests.udid + "\n")
            try api.touch("print-disabled", "")
            if let runtimeRoot {
                let rootField = #","runtimeRoot":"\#(runtimeRoot)""#
                try api.touch("list.json", """
                {"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],
                 "runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"type-17"}]\(rootField)}],
                 "devices":{},"pairs":{}}
                """)
            }
        }

        var devices: URL { box.dir.appending(path: "devices") }
        var paths: SimServices.Paths { SimServices.Paths(launchdRoot: box.dir.appending(path: "launchd"), devicesRoot: devices) }

        func setState(_ udid: String, _ state: Int) throws {
            let folder = devices.appending(path: udid)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["state": state], format: .xml, options: 0)
                .write(to: folder.appending(path: "device.plist"))
            try FileManager.default.createDirectory(at: paths.launchdRoot, withIntermediateDirectories: true)
        }

        func disabled(_ udid: String) -> [String: Bool]? {
            (try? Data(contentsOf: paths.disabledPlist(udid: udid)))
                .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Bool] }
        }

        func ensurePrivate() async throws -> (status: Int32?, job: CLIJob) {
            try await api.run(["ensure", "--json", "--private", "--label", "wt", "--worktree", api.worktree.path])
        }

        /// `sim services --worktree <the checkout> --json`; nil = not its document.
        func checkoutServices(_ args: [String]) async throws -> SlotsSimCheckoutServices? {
            let result = try await api.run(["services", "--worktree", api.worktree.path, "--json"] + args)
            guard case .value(let state) = api.decode(result.job, SlotsSimCheckoutServices.kind, as: SlotsSimCheckoutServices.self) else {
                return nil
            }
            return state
        }

        func services(_ udid: String, _ args: [String] = []) async throws -> (status: Int32?, job: CLIJob, state: SlotsSimServicesState?) {
            let result = try await api.run(["services", udid, "--json"] + args)
            guard case .value(let state) = api.decode(result.job, SlotsSimServicesState.kind, as: SlotsSimServicesState.self) else {
                return (result.status, result.job, nil)
            }
            return (result.status, result.job, state)
        }
    }

    static let defaults = SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff)

    @Test func aNewPrivateSimulatorIsSlimmedBeforeItsFirstBoot() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        let result = try await fixture.ensurePrivate()
        #expect(result.status == 0)
        let written = try #require(fixture.disabled(Self.udid))
        #expect(Set(written.keys) == Self.defaults && written.values.allSatisfy { $0 })
        #expect(result.job.stderr.contains("xcslot: simulator slimmed: 15 service groups off (widgets, siri,"))
        #expect(result.job.stderr.contains("keep one with simulator_services"))
        // No catalog runtime root: no drift check, no extra simctl call.
        #expect(fixture.api.calls.last == "simctl create ptr-wt-iPhone 17 type-17 rt-27")
        #expect(!fixture.api.calls.contains { $0.contains("runtimes") || $0.contains("spawn") }, "\(fixture.api.calls)")
    }

    // MARK: a checkout's list (#1517, ADR 0059)

    /// The first boot already has the checkout's services; a change later leaves the existing device's own list alone.
    @Test func aNewPrivateSimulatorStartsWithItsCheckoutsServices() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        let stored = try await fixture.checkoutServices(["--keep", "icloud.cloudkit"])
        let off = SlotsSimServices.offList(overrides: ["icloud.cloudkit": true])
        #expect(stored == SlotsSimCheckoutServices(worktree: fixture.api.worktree.path, off: off, isDefault: false))
        #expect(fixture.api.calls.isEmpty, "storing a list runs no simctl")
        _ = try await fixture.ensurePrivate()
        #expect(Set(try #require(fixture.disabled(Self.udid)).keys) == SlotsSimServices.disabledLabels(off: off))
        #expect(try fixture.api.registry.entries().first?.servicesOff == off)

        let reset = try await fixture.checkoutServices(["--defaults"])
        #expect(reset?.isDefault == true && reset?.off == SlotsSimServices.defaultOff)
        #expect(try await fixture.checkoutServices([])?.isDefault == true)
        try fixture.api.setDevices([(Self.udid, "ptr-wt-iPhone 17", "Shutdown")])
        _ = try await fixture.ensurePrivate()
        #expect(try fixture.api.registry.entries().first?.servicesOff == off)
    }

    /// Another checkout's list, or an unreadable file, never reaches the device: the built-in defaults, and the ensure works.
    @Test func aNewPrivateSimulatorWithoutAStoredListGetsTheDefaults() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        try fixture.api.registry.setCheckoutServices(worktree: fixture.box.dir.path, off: ["pim"])
        #expect(try await fixture.ensurePrivate().status == 0)
        #expect(Set(try #require(fixture.disabled(Self.udid)).keys) == Self.defaults)
        #expect(try fixture.api.registry.entries().first?.servicesOff == nil)
    }

    @Test func aListForAMissingCheckoutIsRefused() async throws {
        let fixture = try Fixture()
        let result = try await fixture.api.run(["services", "--worktree", fixture.box.dir.path + "/gone", "--json", "--keep", "pim"])
        #expect(result.status == 1 && result.job.stdout.contains(#""kind":"error""#))
        #expect(fixture.api.registry.checkoutServices().isEmpty)
    }

    @Test func everyEnsureRewritesAMissingOrStaleFile() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try FileManager.default.removeItem(at: fixture.paths.disabledPlist(udid: Self.udid))
        try fixture.api.setDevices([(Self.udid, "ptr-wt-iPhone 17", "Shutdown")])
        let again = try await fixture.ensurePrivate()
        #expect(again.status == 0)
        #expect(Set(try #require(fixture.disabled(Self.udid)).keys) == Self.defaults)
        // Stale: an entry of ours was dropped, CoreSimulator added its own.
        var stale = try #require(fixture.disabled(Self.udid))
        stale["com.apple.chronod"] = nil
        stale["com.apple.companionappd"] = false
        try PropertyListSerialization.data(fromPropertyList: stale, format: .xml, options: 0)
            .write(to: fixture.paths.disabledPlist(udid: Self.udid))
        _ = try await fixture.ensurePrivate()
        let fixed = try #require(fixture.disabled(Self.udid))
        #expect(fixed["com.apple.chronod"] == true && fixed["com.apple.companionappd"] == false)
    }

    /// Booted: never written; noted as slimmed only when its file already says so.
    @Test func aBootedSimulatorIsNotWrittenAndNotedOnlyWhenItsFileMatches() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 3)
        let unslimmed = try await fixture.ensurePrivate()
        #expect(unslimmed.status == 0)
        #expect(fixture.disabled(Self.udid) == nil)
        #expect(!unslimmed.job.stderr.contains("simulator slimmed:"))
        try fixture.setState(Self.udid, 1)
        try fixture.api.setDevices([(Self.udid, "ptr-wt-iPhone 17", "Shutdown")])
        _ = try await fixture.ensurePrivate()
        try fixture.setState(Self.udid, 3)
        let slimmed = try await fixture.ensurePrivate()
        #expect(slimmed.job.stderr.contains("simulator slimmed:"))
    }

    /// Fails open: the ensure succeeds, the note says why it isn't slimmed, `sim services` reports the failure.
    @Test func aFileThatCannotBeWrittenIsNotedAndTheEnsureSucceeds() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        let elsewhere = try fixture.box.makeDir("elsewhere")
        try FileManager.default.createSymbolicLink(
            at: fixture.paths.disabledPlist(udid: Self.udid).deletingLastPathComponent(), withDestinationURL: elsewhere)
        let result = try await fixture.ensurePrivate()
        #expect(result.status == 0)
        #expect(result.job.stderr.contains("xcslot: could not slim ptr-wt-iPhone 17 ("))
        #expect(!result.job.stderr.contains("simulator slimmed"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        let services = try await fixture.services(Self.udid, ["--off", "pim"])
        #expect(services.status == 1 && services.job.stdout.contains("off-list stored; disabled.plist not written"))
        #expect(try fixture.api.registry.entries().first?.servicesOff == SlotsSimServices.offList(overrides: ["pim": false]))
    }

    @Test func aNamedSimulatorThatIsNotPrivateIsNeverTouched() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        let result = try await fixture.api.run(["ensure", "--json", "--name", "Mine", "--type", "iPhone 17", "--worktree", fixture.api.worktree.path])
        #expect(result.status == 0)
        #expect(fixture.disabled(Self.udid) == nil)
        #expect(!result.job.stderr.contains("slimmed"))
        let services = try await fixture.services(Self.udid)
        #expect(services.state?.slimmed == false && services.state?.off == [])
        #expect(fixture.disabled(Self.udid) == nil)
        // An outside (unregistered) simulator: refused, untouched.
        try fixture.setState(Self.other, 1)
        let outside = try await fixture.services(Self.other, ["--off", "icloud"])
        #expect(outside.status == 1 && outside.job.stdout.contains(#""kind":"error""#))
        #expect(fixture.disabled(Self.other) == nil)
    }

    @Test func servicesSetsTheListWritesAShutDownDeviceAndGoesBackToTheDefaults() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        let keep = try await fixture.services(Self.udid, ["--keep", "icloud", "--off", "storekit"])
        let state = try #require(keep.state)
        #expect(keep.status == 0 && state.slimmed && !state.isDefault && state.written)
        #expect(!state.off.contains("icloud") && !state.off.contains("icloud.cloudkit") && state.off.contains("storekit"))
        let written = try #require(fixture.disabled(Self.udid))
        #expect(written["com.apple.cloudd"] == nil && written["com.apple.storekitd"] == true)
        #expect(try fixture.api.registry.entries().first?.servicesOff == state.off)
        // Read only: nothing changes.
        let read = try await fixture.services(Self.udid)
        #expect(read.state?.off == state.off && read.state?.written == false)
        let reset = try await fixture.services(Self.udid, ["--defaults"])
        #expect(reset.state?.isDefault == true && reset.state?.off == SlotsSimServices.defaultOff && reset.state?.written == true)
        #expect(Set(try #require(fixture.disabled(Self.udid)).keys) == Self.defaults)
        #expect(try fixture.api.registry.entries().first?.servicesOff == nil)
        // `sim list` shows a private sim's resolved list.
        let list = try await fixture.api.run(["list", "--json", "--registry"])
        guard case .value(let sims) = fixture.api.decode(list.job, SlotsSimList.kind, as: SlotsSimList.self) else {
            Issue.record("sim list: \(list.job.stdout)")
            return
        }
        #expect(sims.sims.first?.servicesOff == SlotsSimServices.defaultOff)
        // `--prefix` filters expiry only: private for slimming is the writer's prefix.
        let other = try await fixture.api.run(["list", "--json", "--registry", "--prefix", "xcslot-"])
        guard case .value(let prefixed) = fixture.api.decode(other.job, SlotsSimList.kind, as: SlotsSimList.self) else {
            Issue.record("sim list: \(other.job.stdout)")
            return
        }
        #expect(prefixed.sims.first?.servicesOff == SlotsSimServices.defaultOff)
    }

    @Test(arguments: [["--off", "icloud.nope"], ["--defaults", "--keep", "pim"], ["--keep"], []])
    func badServicesArgumentsAreUsageErrors(_ args: [String]) async throws {
        let fixture = try Fixture()
        let json = args.isEmpty ? [] : ["--json"]
        let result = try await fixture.api.run(["services", Self.udid] + json + args)
        #expect(result.status == 64)
    }

    @Test func checkReportsLabelsLaunchdStillRuns() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try fixture.setState(Self.udid, 3)
        let labels = Self.defaults.subtracting(["com.apple.chronod", "com.apple.bird"])
        try fixture.api.touch("print-disabled", "\tdisabled services = {\n" + labels.map { "\t\t\"\($0)\" => disabled\n" }.joined()
            + "\t\t\"com.apple.chronod\" => enabled\n\t}\n")
        let checked = try await fixture.services(Self.udid, ["--check"])
        #expect(checked.state?.notApplied == ["com.apple.bird", "com.apple.chronod"])
        #expect(fixture.api.calls.last == "simctl spawn \(Self.udid) launchctl print-disabled system")
        let unchecked = try await fixture.services(Self.udid)
        #expect(unchecked.state?.notApplied == nil)
    }

    @Test func driftIsNotedOncePerRuntimeAndShownByServices() async throws {
        let runtime = try CLISandbox().dir.appending(path: "runtime")
        let daemons = runtime.appending(path: "System/Library/LaunchDaemons")
        try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
        // Every table label but two.
        for label in SlotsSimServices.allLabels.subtracting(["com.apple.bird", "com.apple.tvremoted"]) {
            try PropertyListSerialization.data(fromPropertyList: ["Label": label], format: .xml, options: 0)
                .write(to: daemons.appending(path: "\(label).plist"))
        }
        let fixture = try Fixture(runtimeRoot: runtime.path)
        try fixture.setState(Self.udid, 1)
        let first = try await fixture.ensurePrivate()
        #expect(first.job.stderr.contains("simulator service table: 2 label(s) not in rt-27 (com.apple.bird, com.apple.tvremoted)"))
        try fixture.api.setDevices([(Self.udid, "ptr-wt-iPhone 17", "Shutdown")])
        let second = try await fixture.ensurePrivate()
        #expect(!second.job.stderr.contains("simulator service table"))
        let services = try await fixture.services(Self.udid)
        #expect(services.state?.unknownLabels == ["com.apple.bird", "com.apple.tvremoted"])
    }

    // MARK: live start (#1363)

    /// A runtime with the CloudKit subgroup's jobs: its daemons load, its `.sync` agents only in a `PostLogOutSync` session.
    static func cloudKitRuntime() throws -> URL {
        let runtime = try CLISandbox().dir.appending(path: "runtime")
        let library = runtime.appending(path: "System/Library")
        for kind in ["LaunchDaemons", "LaunchAgents"] {
            try FileManager.default.createDirectory(at: library.appending(path: kind), withIntermediateDirectories: true)
        }
        for label in ["com.apple.cloudd", "com.apple.ckdiscretionaryd", "com.apple.cksharingmanagementd", "com.apple.syncdefaultsd"] {
            try PropertyListSerialization.data(fromPropertyList: ["Label": label], format: .xml, options: 0)
                .write(to: library.appending(path: "LaunchDaemons/\(label).plist"))
        }
        for label in ["com.apple.cloudd.sync", "com.apple.ckdiscretionaryd.sync", "com.apple.syncdefaultsd.sync"] {
            try PropertyListSerialization.data(
                fromPropertyList: ["Label": label, "LimitLoadToSessionType": "PostLogOutSync"], format: .xml, options: 0)
                .write(to: library.appending(path: "LaunchAgents/\(label).plist"))
        }
        return runtime
    }

    @Test func keepingAGroupOnABootedDeviceStartsItsJobsAndReportsTheRest() async throws {
        let runtime = try Self.cloudKitRuntime()
        let fixture = try Fixture(runtimeRoot: runtime.path)
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try fixture.setState(Self.udid, 3)
        try fixture.api.touch("bootstrap-fails-com.apple.cksharingmanagementd")
        let kept = try await fixture.services(Self.udid, ["--keep", "icloud.cloudkit"])
        let state = try #require(kept.state)
        #expect(kept.status == 0 && !state.written)
        #expect(state.started == ["com.apple.ckdiscretionaryd", "com.apple.cloudd", "com.apple.syncdefaultsd"])
        #expect(state.startsAtNextBoot == ["com.apple.cksharingmanagementd"])
        let calls = fixture.api.calls
        #expect(calls.contains("simctl spawn \(Self.udid) launchctl enable system/com.apple.cloudd"))
        #expect(calls.contains("simctl spawn \(Self.udid) launchctl bootstrap system \(runtime.path)/System/Library/LaunchDaemons/com.apple.cloudd.plist"))
        #expect(calls.contains("simctl spawn \(Self.udid) launchctl enable system/com.apple.cloudd.sync"))
        #expect(!calls.contains { $0.contains("System/Library/LaunchAgents") }, "a PostLogOutSync agent never loads")
        // Every label `enable` turned on: launchd wrote `false` for it, which is ours to undo.
        let live = try #require(try fixture.api.registry.entries().first?.servicesLive)
        #expect(Set(live) == SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff)
            .subtracting(SlotsSimServices.disabledLabels(off: state.off)))

        // launchd's own write while booted, then off again while shut down: our write sets them back.
        let enabled = Dictionary(uniqueKeysWithValues: live.map { ($0, false) })
        var file = try #require(fixture.disabled(Self.udid))
        file.merge(enabled) { $1 }
        try PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0)
            .write(to: fixture.paths.disabledPlist(udid: Self.udid))
        try fixture.setState(Self.udid, 1)
        let off = try await fixture.services(Self.udid, ["--defaults"])
        #expect(off.state?.written == true && off.state?.started == nil)
        #expect(try #require(fixture.disabled(Self.udid))["com.apple.cloudd"] == true)
        #expect(try fixture.api.registry.entries().first?.servicesLive == nil)
    }

    /// An ensure of a shut-down device sets launchd's `false` for a label started live back, and forgets the record.
    @Test func anEnsureUndoesALiveStartTheListTurnedOffAgain() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try fixture.api.registry.setServicesLive(udid: Self.udid, adding: ["com.apple.cloudd"])
        var file = try #require(fixture.disabled(Self.udid))
        file["com.apple.cloudd"] = false
        try PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0)
            .write(to: fixture.paths.disabledPlist(udid: Self.udid))
        try fixture.api.setDevices([(Self.udid, "ptr-wt-iPhone 17", "Shutdown")])
        _ = try await fixture.ensurePrivate()
        #expect(fixture.disabled(Self.udid)?["com.apple.cloudd"] == true)
        #expect(try fixture.api.registry.entries().first?.servicesLive == nil)
    }

    /// Booted: launchd's `false` for a label started live counts as in place only while the list keeps it on.
    @Test func aBootedDeviceIsSlimmedOnlyWhileItsLiveStartsAreKept() async throws {
        let fixture = try Fixture(runtimeRoot: try Self.cloudKitRuntime().path)
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try fixture.setState(Self.udid, 3)
        _ = try await fixture.services(Self.udid, ["--keep", "icloud.cloudkit"])
        // What launchd's `enable` writes for each label it turned on.
        var file = try #require(fixture.disabled(Self.udid))
        let live = try #require(try fixture.api.registry.entries().first?.servicesLive)
        #expect(!live.isEmpty)
        for label in live { file[label] = false }
        try PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0)
            .write(to: fixture.paths.disabledPlist(udid: Self.udid))
        #expect(try await fixture.ensurePrivate().job.stderr.contains("simulator slimmed:"))
        _ = try await fixture.services(Self.udid, ["--defaults"])
        #expect(!(try await fixture.ensurePrivate().job.stderr.contains("simulator slimmed:")))
    }

    @Test func aChangeThatOnlyTurnsServicesOffStartsNothing() async throws {
        let fixture = try Fixture(runtimeRoot: try Self.cloudKitRuntime().path)
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try fixture.setState(Self.udid, 3)
        let off = try await fixture.services(Self.udid, ["--off", "storekit"])
        #expect(off.state?.started == [] && off.state?.startsAtNextBoot == [])
        #expect(!fixture.api.calls.contains { $0.contains("launchctl enable") || $0.contains("launchctl bootstrap") })
        #expect(try fixture.api.registry.entries().first?.servicesLive == nil)
    }

    /// No runtime root to find the jobs in: every label turned on waits for the next boot.
    @Test func aBootedDeviceWhoseRuntimeCannotBeReadStartsAtItsNextBoot() async throws {
        let fixture = try Fixture()
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        try fixture.setState(Self.udid, 3)
        let kept = try await fixture.services(Self.udid, ["--keep", "icloud.drive"])
        #expect(kept.state?.started == [])
        #expect(kept.state?.startsAtNextBoot == ["com.apple.bird", "com.apple.cloudd"])
        #expect(!fixture.api.calls.contains { $0.contains("launchctl") })
    }

    @Test func aShutDownDeviceStartsNothingLive() async throws {
        let fixture = try Fixture(runtimeRoot: try Self.cloudKitRuntime().path)
        try fixture.setState(Self.udid, 1)
        _ = try await fixture.ensurePrivate()
        let kept = try await fixture.services(Self.udid, ["--keep", "icloud.cloudkit"])
        #expect(kept.state?.written == true && kept.state?.started == nil && kept.state?.startsAtNextBoot == nil)
        #expect(!fixture.api.calls.contains { $0.contains("launchctl") })
    }

    /// `sim services` on a runtime nobody checked lists the runtimes itself.
    @Test func servicesChecksAnUncheckedRuntime() async throws {
        let fixture = try Fixture()
        try fixture.api.registry.register(udid: Self.udid, worktree: fixture.api.worktree.path, name: "ptr-wt-iPhone 17", runtime: "rt-27")
        let services = try await fixture.services(Self.udid)
        // The fake's runtimes have no root: nothing readable, nothing recorded.
        #expect(services.state?.unknownLabels == nil)
        #expect(fixture.api.calls == ["simctl list runtimes -j"])
    }

    // MARK: isolated run

    /// Once per device, and a device with nothing off isn't tracked (no note, no check: the run may `exec`).
    @Test func anIsolatedRunNotesADeviceOnceAndSkipsOneWithNothingOff() async throws {
        let fixture = try SimIsolationCLITests.Fixture()
        try fixture.box.store.sims.register(
            udid: Self.udid, worktree: fixture.sim.worktree.path, name: SimIsolationCLITests.privateName, runtime: "rt-27")
        let device = fixture.devices.appending(path: Self.udid)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1], format: .xml, options: 0).write(to: device.appending(path: "device.plist"))
        let launchd = try fixture.box.makeDir("launchd")
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, SimServices.launchdRootVariable: launchd.path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        let twice = [try fixture.box.fakeXcodebuild(), "-c", "exit 0", "test", "-destination", SimIsolationCLITests.destination,
                     "-destination", SimIsolationCLITests.destination]
        let result = try await fixture.run(twice, env: env)
        #expect(result.status == 0)
        #expect(result.job.stderr.components(separatedBy: "simulator slimmed").count == 2, "\(result.job.stderr)")
        // Shut down again, everything kept.
        try FileManager.default.removeItem(at: launchd.appending(path: "com.apple.CoreSimulator.SimDevice.\(Self.udid)"))
        try fixture.box.store.sims.setServices(udid: Self.udid, off: [])
        let kept = try await fixture.run(twice, env: env)
        #expect(kept.status == 0 && !kept.job.stderr.contains("slimmed"))
        #expect(!fixture.sim.calls.contains { $0.contains("spawn") }, "\(fixture.sim.calls)")
    }

    /// The shim's split (#1011): the test step's inner run gets an `id=` and checks nothing; the split checks after it.
    @Test func theShimsTestSplitChecksTheSimulatorItsTestStepBooted() async throws {
        let split = try TestSplitCLITests.Fixture()
        let box = split.base.box
        let checkout = try box.makeDir("checkout")
        let devices = try box.makeDir("devices")
        let launchd = try box.makeDir("launchd")
        let sims = try box.makeDir("sims")
        let name = "ptr-co-iPhone 17"
        try box.store.sims.register(udid: Self.udid, worktree: SimAPI.canonical(checkout.path), name: name, runtime: "rt-27")
        let device = devices.appending(path: "\(Self.udid)/device.plist")
        try FileManager.default.createDirectory(at: device.deletingLastPathComponent(), withIntermediateDirectories: true)
        func state(_ value: Int) throws {
            try PropertyListSerialization.data(fromPropertyList: ["state": value], format: .xml, options: 0).write(to: device)
        }
        try state(1)
        try Data("\t\t\"com.apple.chronod\" => enabled\n".utf8).write(to: sims.appending(path: "print-disabled"))
        try split.base.set("host-blocks")
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, "FAKE_SIM_DIR": sims.path, "XCSLOT_SIM_PREFIX": "ptr-",
            "XCSLOT_CHECKOUT": checkout.path, "XCSLOT_CHECKOUT_LABEL": "co",
            SimServices.devicesRootVariable: devices.path, SimServices.launchdRootVariable: launchd.path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        let arguments = ["test", "-scheme", "App", "-destination", "platform=iOS Simulator,name=iPhone 17"]
        let job = try box.launch(["shim", "xcodebuild", "--"] + arguments, cwd: split.base.project, env: split.base.environment(env))
        #expect(await eventually { FileManager.default.fileExists(atPath: split.base.vm.appending(path: "host-testing").path) })
        try state(3)
        try split.base.set("go")
        #expect(await job.wait() == 0, "\(job.stderr)")
        #expect(job.stderr.contains("xcslot: simulator slimmed: 15 service groups off"))
        #expect(job.stderr.contains("xcslot: \(name) (\(Self.udid)) booted with"), "\(job.stderr)")
    }

    /// #1517: a simulator the run itself creates has its checkout's services before the run's command can boot it.
    @Test func aRunThatCreatesItsSimulatorGivesItTheCheckoutsServicesFirst() async throws {
        let fixture = try SimIsolationCLITests.Fixture()
        let device = fixture.devices.appending(path: Self.udid)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1], format: .xml, options: 0).write(to: device.appending(path: "device.plist"))
        try Data((Self.udid + "\n").utf8).write(to: fixture.sim.sims.appending(path: "new-udid"))
        let launchd = try fixture.box.makeDir("launchd")
        let off = SlotsSimServices.offList(overrides: ["icloud.cloudkit": true])
        try fixture.box.store.sims.setCheckoutServices(worktree: fixture.sim.worktree.path, off: off)
        let paths = SimServices.Paths(launchdRoot: launchd, devicesRoot: fixture.devices)
        let seen = fixture.box.dir.appending(path: "seen.plist")
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, SimServices.launchdRootVariable: launchd.path,
            "DISABLED": paths.disabledPlist(udid: Self.udid).path, "SEEN": seen.path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        let command = [try fixture.box.fakeXcodebuild(), "-c", #"/bin/cp "$DISABLED" "$SEEN""#, "test", "-destination", SimIsolationCLITests.destination]
        let result = try await fixture.run(command, env: env)
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.sim.calls.contains { $0.hasPrefix("simctl create ") }, "\(fixture.sim.calls)")
        let written = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: seen), format: nil) as? [String: Bool])
        #expect(Set(written.keys) == SlotsSimServices.disabledLabels(off: off))
    }

    @Test func anIsolatedRunSlimsTheSimulatorItWillBootAndChecksItAfter() async throws {
        let fixture = try SimIsolationCLITests.Fixture()
        let name = SimIsolationCLITests.privateName
        try fixture.box.store.sims.register(udid: Self.udid, worktree: fixture.sim.worktree.path, name: name, runtime: "rt-27")
        let device = fixture.devices.appending(path: Self.udid)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1], format: .xml, options: 0).write(to: device.appending(path: "device.plist"))
        let launchd = fixture.box.dir.appending(path: "launchd")
        try FileManager.default.createDirectory(at: launchd, withIntermediateDirectories: true)
        // launchd says one off label still runs.
        try Data("\t\t\"com.apple.chronod\" => enabled\n".utf8).write(to: fixture.sim.sims.appending(path: "print-disabled"))
        let boot = #"/usr/bin/plutil -replace state -integer 3 "$DEVICE_PLIST"; echo "args=$0 $1 $2""#
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, SimServices.launchdRootVariable: launchd.path,
            "DEVICE_PLIST": device.appending(path: "device.plist").path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        let command = [try fixture.box.fakeXcodebuild(), "-c", boot, "test", "-destination", SimIsolationCLITests.destination]
        let result = try await fixture.run(command, env: env)
        #expect(result.status == 0)
        #expect(result.job.stdout.contains("id=\(Self.udid)"))
        let paths = SimServices.Paths(launchdRoot: launchd, devicesRoot: fixture.devices)
        let written = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: paths.disabledPlist(udid: Self.udid)), format: nil) as? [String: Bool])
        #expect(Set(written.keys) == Self.defaults)
        #expect(result.job.stderr.contains("xcslot: simulator slimmed: 15 service groups off"))
        #expect(result.job.stderr.contains("booted with \(Self.defaults.count) service(s) it should run without"))
        #expect(fixture.sim.calls == ["simctl spawn \(Self.udid) launchctl print-disabled system"])
        // Booted now: the next run writes nothing, notes nothing, checks nothing.
        let again = try await fixture.run(command, env: env)
        #expect(again.status == 0 && !again.job.stderr.contains("slimmed") && !again.job.stderr.contains("booted with"))
        #expect(fixture.sim.calls.count == 1)
    }

    /// #1361: a parallel run's clone of the slimmed simulator gets its off-list before it boots, and its launchd folder
    /// goes once xcodebuild deleted it. The fake waits for the file (as a real clone boots ~0.4 s in) and reports it.
    @Test(arguments: [true, false])
    func aParallelRunSlimsTheClonesOfItsSimulator(_ parallel: Bool) async throws {
        let fixture = try SimIsolationCLITests.Fixture()
        let name = SimIsolationCLITests.privateName
        try fixture.box.store.sims.register(udid: Self.udid, worktree: fixture.sim.worktree.path, name: name, runtime: "rt-27")
        let device = fixture.devices.appending(path: Self.udid)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1], format: .xml, options: 0).write(to: device.appending(path: "device.plist"))
        let launchd = try fixture.box.makeDir("launchd")
        let clones = fixture.box.dir.appending(path: "XCTestDevices")
        let paths = SimServices.Paths(launchdRoot: launchd, devicesRoot: clones)
        let clone = clones.appending(path: Self.other)
        // As xcodebuild: create the clone shut down, boot it once its file is there, delete it at the end. Without a file
        // the fake gives up (exit 7) after ~30 s instead of outliving the test.
        let create = #"""
            mkdir -p "$CLONE" && /usr/bin/plutil -create xml1 "$CLONE/device.plist" && \
            /usr/bin/plutil -insert name -string "$CLONE_NAME" "$CLONE/device.plist" && \
            /usr/bin/plutil -insert state -integer 1 "$CLONE/device.plist" || exit 9

            """#
        let script = create + (parallel ? #"""
            n=0; while [ ! -f "$CLONE_FILE" ]; do n=$((n + 1)); [ $n -gt 3000 ] && exit 7; sleep 0.01; done
            /usr/bin/plutil -replace state -integer 3 "$CLONE/device.plist"; echo clone-booted-slimmed; rm -rf "$CLONE"
            """# : "echo plain-run")
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, SimServices.launchdRootVariable: launchd.path,
            SimClones.rootVariable: clones.path, "CLONE": clone.path, "CLONE_NAME": "Clone 1 of \(name)",
            "CLONE_FILE": paths.disabledPlist(udid: Self.other).path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        var command = [try fixture.box.fakeXcodebuild(), "-c", script, "test", "-destination", SimIsolationCLITests.destination]
        if parallel { command += ["-parallel-testing-enabled", "YES"] }
        let result = try await fixture.run(command, env: env)
        #expect(result.status == 0, "\(result.job.stderr)")
        if parallel {
            #expect(result.job.stdout.contains("clone-booted-slimmed"))
            #expect(!FileManager.default.fileExists(atPath: paths.disabledPlist(udid: Self.other).deletingLastPathComponent().path))
            #expect(!result.job.stderr.contains("booted before it could be slimmed"), "\(result.job.stderr)")
        } else {
            // No parallel flag: no watch, nothing written for the folder it made.
            #expect(result.job.stdout.contains("plain-run"))
            #expect(!FileManager.default.fileExists(atPath: paths.disabledPlist(udid: Self.other).deletingLastPathComponent().path))
        }
    }

    /// #1361: a clone of the simulator already booting when the watch sees it is noted (it runs every service).
    @Test func aCloneAlreadyBootedIsNoted() async throws {
        let fixture = try SimIsolationCLITests.Fixture()
        let name = SimIsolationCLITests.privateName
        try fixture.box.store.sims.register(udid: Self.udid, worktree: fixture.sim.worktree.path, name: name, runtime: "rt-27")
        let device = fixture.devices.appending(path: Self.udid)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1], format: .xml, options: 0).write(to: device.appending(path: "device.plist"))
        let launchd = try fixture.box.makeDir("launchd")
        let clone = try fixture.box.makeDir("XCTestDevices/\(Self.other)")
        try PropertyListSerialization.data(fromPropertyList: ["state": 3, "name": "Clone 1 of \(name)"], format: .xml, options: 0)
            .write(to: clone.appending(path: "device.plist"))
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, SimServices.launchdRootVariable: launchd.path,
            SimClones.rootVariable: clone.deletingLastPathComponent().path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        let command = [try fixture.box.fakeXcodebuild(), "-c", "exit 0", "test", "-destination", SimIsolationCLITests.destination,
                       "-parallel-testing-worker-count", "2"]
        let result = try await fixture.run(command, env: env)
        #expect(result.status == 0)
        #expect(result.job.stderr.contains("xcslot: Clone 1 of \(name) (\(Self.other)) booted before it could be slimmed"), "\(result.job.stderr)")
        #expect(!FileManager.default.fileExists(atPath: launchd.appending(path: "com.apple.CoreSimulator.SimDevice.\(Self.other)").path))
    }

    /// #1361 through the shim's split: the test step's inner run sees an `id=`, so the split watches the clones.
    @Test func theShimsTestSplitSlimsTheClonesItsParallelTestStepMakes() async throws {
        let split = try TestSplitCLITests.Fixture()
        let box = split.base.box
        let checkout = try box.makeDir("checkout")
        let devices = try box.makeDir("devices")
        let launchd = try box.makeDir("launchd")
        let clones = try box.makeDir("XCTestDevices")
        let name = "ptr-co-iPhone 17"
        try box.store.sims.register(udid: Self.udid, worktree: SimAPI.canonical(checkout.path), name: name, runtime: "rt-27")
        let device = devices.appending(path: "\(Self.udid)/device.plist")
        try FileManager.default.createDirectory(at: device.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1], format: .xml, options: 0).write(to: device)
        try split.base.set("host-blocks")
        let env = [
            "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, "FAKE_SIM_DIR": try box.makeDir("sims").path, "XCSLOT_SIM_PREFIX": "ptr-",
            "XCSLOT_CHECKOUT": checkout.path, "XCSLOT_CHECKOUT_LABEL": "co", SimClones.rootVariable: clones.path,
            SimServices.devicesRootVariable: devices.path, SimServices.launchdRootVariable: launchd.path,
            "DEVELOPER_DIR": try SimRuntimeSupportTests.makeXcode(in: box.dir, "Xcode-27.2", ios: "27.2").path,
        ]
        let arguments = ["test", "-scheme", "App", "-destination", "platform=iOS Simulator,name=iPhone 17", "-parallel-testing-worker-count", "2"]
        let job = try box.launch(["shim", "xcodebuild", "--"] + arguments, cwd: split.base.project, env: split.base.environment(env))
        #expect(await eventually { FileManager.default.fileExists(atPath: split.base.vm.appending(path: "host-testing").path) })
        let paths = SimServices.Paths(launchdRoot: launchd, devicesRoot: clones)
        let clone = clones.appending(path: Self.other)
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["state": 1, "name": "Clone 1 of \(name)"], format: .xml, options: 0)
            .write(to: clone.appending(path: "device.plist"))
        #expect(await waitFor { FileManager.default.fileExists(atPath: paths.disabledPlist(udid: Self.other).path) })
        try FileManager.default.removeItem(at: clone)
        try split.base.set("go")
        #expect(await job.wait() == 0, "\(job.stderr)")
        #expect(!FileManager.default.fileExists(atPath: paths.disabledPlist(udid: Self.other).deletingLastPathComponent().path))
    }
}
