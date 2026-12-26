import Darwin
import Foundation
import Slots
import SlotsClient
import Testing

/// `xcslot sim list|ensure|delete|expire|import --json` (ADR 0030, #1060) end to end over a fake `xcrun`. Like
/// `SimEnsureCLITests`' fake: one fixed temp path (Gatekeeper), behaviour from `FAKE_SIM_DIR`: `simctl list …` prints
/// `list.json` (fails while `list-fails` exists); `create` prints `new-udid`; `delete <u>` fails with the text of
/// `delete-fails-<u>` when it exists (exit 3); `shutdown <u>` fails when `shutdown-fails` exists; `spawn … launchctl`:
/// `enable` succeeds, `bootstrap system <path>` loads `<file name>` (marker `loaded-<name>`) unless
/// `bootstrap-fails-<name>` exists, `print system/<label>` succeeds while loaded, anything else prints `print-disabled`;
/// every call is logged. Slimming reads and writes only the sandbox's `devices/` and `launchd/`.
@Suite(.timeLimit(.minutes(1))) struct SimAPICLITests {
    static let fakeXcrun: String = {
        let script = """
            #!/bin/sh
            echo "$*" >> "$FAKE_SIM_DIR/log"
            case "$2" in
              list)
                if [ -e "$FAKE_SIM_DIR/list-fails" ]; then echo "list exploded" >&2; exit 2; fi
                cat "$FAKE_SIM_DIR/list.json" ;;
              create) cat "$FAKE_SIM_DIR/new-udid" ;;
              delete)
                if [ -e "$FAKE_SIM_DIR/delete-fails-$3" ]; then cat "$FAKE_SIM_DIR/delete-fails-$3" >&2; exit 3; fi
                exit 0 ;;
              shutdown)
                if [ -e "$FAKE_SIM_DIR/shutdown-fails" ]; then echo "shutdown exploded" >&2; exit 4; fi
                exit 0 ;;
              spawn)
                case "$5" in
                  enable) exit 0 ;;
                  bootstrap)
                    label=$(basename "$7" .plist)
                    if [ -e "$FAKE_SIM_DIR/bootstrap-fails-$label" ]; then exit 2; fi
                    : > "$FAKE_SIM_DIR/loaded-$label"; exit 0 ;;
                  print)
                    label=${6#system/}
                    if [ -e "$FAKE_SIM_DIR/loaded-$label" ]; then exit 0; fi
                    exit 113 ;;
                  *) cat "$FAKE_SIM_DIR/print-disabled" ;;
                esac ;;
              *) exit 1 ;;
            esac

            """
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-fake-xcrun-api-v2")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appending(path: "xcrun").path
        if (try? String(contentsOfFile: path, encoding: .utf8)) != script || !FileManager.default.isExecutableFile(atPath: path) {
            let temp = dir.appending(path: "xcrun.tmp-\(getpid())").path
            try? script.write(toFile: temp, atomically: false, encoding: .utf8)
            chmod(temp, 0o755)
            rename(temp, path)
        }
        return path
    }()

    static let old = Date(timeIntervalSinceNow: -30 * 86_400)

    struct Fixture {
        let box: CLISandbox
        let sims: URL
        let worktree: URL

        /// `devices`: (udid, name, state) on runtime `rt-27`.
        init(devices: [(String, String, String)] = []) throws {
            box = try CLISandbox()
            sims = try box.makeDir("sims")
            worktree = try box.makeDir("wt")
            try setDevices(devices)
            try Data("NEW-UDID\n".utf8).write(to: sims.appending(path: "new-udid"))
        }

        func setDevices(_ devices: [(String, String, String)]) throws {
            let listed = devices.map { udid, name, state in
                #"{"name":"\#(name)","udid":"\#(udid)","state":"\#(state)","isAvailable":true,"dataPath":"/devs/\#(udid)/data"}"#
            }.joined(separator: ",")
            try Data("""
            {"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],
             "runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"type-17"}]}],
             "devices":{"rt-27":[\(listed)]},"pairs":{}}
            """.utf8).write(to: sims.appending(path: "list.json"))
        }

        /// iOS 26.0 (`rt-26`) and 27.0 (`rt-27`), both running iPhone 17; `devices`: (udid, name, runtime), shut down.
        func setRuntimes(_ devices: [(String, String, String)]) throws {
            let lists = Dictionary(grouping: devices, by: \.2).map { runtime, list in
                "\"\(runtime)\":[" + list.map { udid, name, _ in
                    #"{"name":"\#(name)","udid":"\#(udid)","state":"Shutdown","isAvailable":true,"dataPath":"/devs/\#(udid)/data"}"#
                }.joined(separator: ",") + "]"
            }
            try Data("""
            {"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],
             "runtimes":[
              {"platform":"iOS","isAvailable":true,"version":"26.0","name":"iOS 26.0","identifier":"rt-26","supportedDeviceTypes":[{"identifier":"type-17"}]},
              {"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"type-17"}]}],
             "devices":{\(lists.joined(separator: ","))},"pairs":{}}
            """.utf8).write(to: sims.appending(path: "list.json"))
        }

        func touch(_ name: String, _ text: String = "") throws {
            try Data(text.utf8).write(to: sims.appending(path: name))
        }

        var registry: SimRegistry { box.store.sims }

        func register(_ udid: String, name: String?, worktree: String? = nil, at date: Date = SimAPICLITests.old) throws {
            try registry.register(udid: udid, worktree: worktree ?? self.worktree.path, name: name, now: date)
        }

        func run(_ args: [String], env: [String: String] = [:]) async throws -> (status: Int32?, job: CLIJob) {
            try await box.run(
                ["sim"] + args,
                env: [
                    "XCSLOT_XCRUN": SimAPICLITests.fakeXcrun, "FAKE_SIM_DIR": sims.path, "XCSLOT_SIM_PREFIX": "ptr-",
                    SimServices.devicesRootVariable: box.dir.appending(path: "devices").path,
                    SimServices.launchdRootVariable: box.dir.appending(path: "launchd").path,
                ].merging(env) { $1 })
        }

        func decode<T: Decodable & Sendable & Equatable>(_ job: CLIJob, _ kind: String, as: T.Type = T.self) -> SlotsSimReply<T> {
            SlotsSimReply<T>.decode(Data(job.stdout.utf8), kind: kind)
        }

        var calls: [String] {
            ((try? String(contentsOf: sims.appending(path: "log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        /// Holds `name`'s ensure lock (in this process) until the returned descriptor is closed.
        func holdEnsureLock(_ name: String) throws -> Int32 {
            try FileManager.default.createDirectory(at: box.store.root, withIntermediateDirectories: true)
            let fd = open(box.store.root.appending(path: SimEnsure.lockName(for: name)).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
            return fd
        }

        /// Holds `udid`'s device lease (an exclusive flock on its lease file) until closed.
        func holdLease(_ udid: String) throws -> Int32 {
            let dir = box.store.root.appending(path: "devices")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fd = open(dir.appending(path: "\(udid).lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
            return fd
        }
    }

    // MARK: list

    @Test func listReportsStateFolderLeaseGoneAndExpiry() async throws {
        let fixture = try Fixture(devices: [("OLD-OFF", "ptr-a-iPhone", "Shutdown"), ("OLD-ON", "ptr-b-iPhone", "Booted"), ("SCRIPT", "mine", "Shutdown")])
        try fixture.register("OLD-OFF", name: "ptr-a-iPhone")
        try fixture.register("OLD-ON", name: "ptr-b-iPhone")
        try fixture.register("SCRIPT", name: "mine")
        try fixture.register("UNLISTED", name: "ptr-c-iPhone", worktree: fixture.box.dir.appending(path: "gone").path)
        try fixture.register("FRESH", name: "ptr-d-iPhone", at: Date())
        let lease = try fixture.holdLease("OLD-ON")
        defer { close(lease) }
        let result = try await fixture.run(["list", "--json"])
        #expect(result.status == 0)
        guard case .value(let list) = fixture.decode(result.job, SlotsSimList.kind, as: SlotsSimList.self) else {
            Issue.record("no sims document: \(result.job.stdout)")
            return
        }
        #expect(list.listed)
        let byUDID = Dictionary(uniqueKeysWithValues: list.sims.map { ($0.udid, $0) })
        #expect(byUDID["OLD-OFF"]?.state == "Shutdown" && byUDID["OLD-OFF"]?.directory == "/devs/OLD-OFF")
        #expect(byUDID["OLD-OFF"]?.expired == true && byUDID["OLD-OFF"]?.leased == false && byUDID["OLD-OFF"]?.gone == false)
        #expect(byUDID["OLD-ON"]?.expired == false, "booted: in use")
        #expect(byUDID["OLD-ON"]?.leased == true)
        #expect(byUDID["OLD-ON"]?.leaseID == nil, "held, by a holder that wrote no claim")
        #expect(byUDID["SCRIPT"]?.expired == false, "not private: a project script's lifecycle")
        #expect(byUDID["UNLISTED"]?.state == nil && byUDID["UNLISTED"]?.expired == true && byUDID["UNLISTED"]?.gone == true)
        #expect(byUDID["FRESH"]?.expired == false)
        // Another prefix makes none private; a short retention expires the fresh one.
        let other = try await fixture.run(["list", "--json", "--prefix", "zzz-"])
        guard case .value(let none) = fixture.decode(other.job, SlotsSimList.kind, as: SlotsSimList.self) else { Issue.record("no document"); return }
        #expect(none.sims.allSatisfy { !$0.expired })
        let short = try await fixture.run(["list", "--json", "--retention-days", "0"])
        guard case .value(let all) = fixture.decode(short.job, SlotsSimList.kind, as: SlotsSimList.self) else { Issue.record("no document"); return }
        #expect(all.sims.first { $0.udid == "FRESH" }?.expired == true)
    }

    @Test func listFiltersAndReportsAFailedDeviceList() async throws {
        let fixture = try Fixture(devices: [("A", "ptr-a", "Shutdown")])
        let nested = try fixture.box.makeDir("wt/nested")
        let sibling = try fixture.box.makeDir("wt2")
        try fixture.register("A", name: "ptr-a")
        try fixture.register("N", name: "ptr-n", worktree: nested.path)
        try fixture.register("S", name: "ptr-s", worktree: sibling.path)
        try fixture.register("G", name: "ptr-g", worktree: fixture.box.dir.appending(path: "gone").path)
        func udids(_ args: [String]) async throws -> [String] {
            let result = try await fixture.run(["list", "--json"] + args)
            guard case .value(let list) = fixture.decode(result.job, SlotsSimList.kind, as: SlotsSimList.self) else { return ["?"] }
            return list.sims.map(\.udid).sorted()
        }
        #expect(try await udids(["--inside", fixture.worktree.path]) == ["A", "N"], "whole components: not wt2")
        #expect(try await udids(["--gone"]) == ["G"])
        try fixture.touch("list-fails")
        let failed = try await fixture.run(["list", "--json"])
        #expect(failed.status == 0)
        guard case .value(let list) = fixture.decode(failed.job, SlotsSimList.kind, as: SlotsSimList.self) else { Issue.record("no document"); return }
        #expect(!list.listed)
        #expect(list.sims.count == 4 && list.sims.allSatisfy { $0.state == nil && !$0.expired })
        // `--registry`: no simctl; leases still probed.
        let calls = fixture.calls.count
        let bare = try await fixture.run(["list", "--json", "--registry"])
        guard case .value(let registry) = fixture.decode(bare.job, SlotsSimList.kind, as: SlotsSimList.self) else { Issue.record("no document"); return }
        #expect(registry.sims.count == 4 && !registry.listed && registry.sims.allSatisfy { $0.leased == false && $0.state == nil })
        #expect(fixture.calls.count == calls)
        // An empty registry runs no simctl at all.
        let empty = try Fixture()
        _ = try await empty.run(["list", "--json"])
        #expect(empty.calls.isEmpty)
    }

    /// A checkout asked for through a link still matches the path it was registered under.
    @Test func listResolvesALinkedInsidePath() async throws {
        let fixture = try Fixture(devices: [("A", "ptr-a", "Shutdown")])
        try fixture.register("A", name: "ptr-a", worktree: try fixture.box.makeDir("wt/nested").path)
        let link = fixture.box.dir.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.worktree)
        let result = try await fixture.run(["list", "--json", "--registry", "--inside", link.appending(path: "nested").path])
        guard case .value(let list) = fixture.decode(result.job, SlotsSimList.kind, as: SlotsSimList.self) else {
            Issue.record("no sims document: \(result.job.stdout)")
            return
        }
        #expect(list.sims.map(\.udid) == ["A"])
    }

    @Test func unsupportedAPIIsAUsageError() async throws {
        let fixture = try Fixture()
        #expect(try await fixture.run(["list", "--json", "--api", "9"]).status == 64)
        #expect(try await fixture.run(["expire", "--json", "--api", "9"]).status == 64)
    }

    // MARK: ensure

    @Test func ensurePrivateCreatesRegistersAndReusesWithoutPruning() async throws {
        let fixture = try Fixture()
        try fixture.register("U-GONE", name: "old", worktree: fixture.box.dir.appending(path: "gone").path)
        let args = ["ensure", "--json", "--private", "--label", "proj-wt", "--worktree", fixture.worktree.path]
        let created = try await fixture.run(args)
        #expect(created.status == 0)
        #expect(fixture.decode(created.job, SlotsSimEnsured.kind) == .value(SlotsSimEnsured(udid: "NEW-UDID", name: "ptr-proj-wt-iPhone 17", created: true)))
        #expect(fixture.calls == ["simctl list -j", "simctl list -j", "simctl create ptr-proj-wt-iPhone 17 type-17 rt-27"],
                "the default type from a first list; no prune")
        #expect(try fixture.registry.entries().first { $0.udid == "NEW-UDID" }?.worktree == fixture.worktree.path)
        try fixture.setDevices([("NEW-UDID", "ptr-proj-wt-iPhone 17", "Shutdown")])
        let reused = try await fixture.run(args + ["--type", "iPhone 17"])
        #expect(fixture.decode(reused.job, SlotsSimEnsured.kind) == .value(SlotsSimEnsured(udid: "NEW-UDID", name: "ptr-proj-wt-iPhone 17", created: false)))
        let touched = try #require(try fixture.registry.entries().first { $0.udid == "NEW-UDID" }?.lastUsed)
        #expect(Date().timeIntervalSince(touched) < 60, "a reuse records the use")
    }

    @Test func ensureErrorsAreDocuments() async throws {
        let fixture = try Fixture(devices: [("OLD", "ptr-4-iPhone", "Shutdown")])
        let other = try fixture.box.makeDir("other")
        try fixture.register("OLD", name: "ptr-4-iPhone", worktree: other.path)
        let owned = try await fixture.run(["ensure", "--json", "--name", "ptr-4-iPhone", "--type", "iPhone 17", "--worktree", fixture.worktree.path])
        #expect(owned.status == 1)
        guard case .error(let error) = fixture.decode(owned.job, SlotsSimEnsured.kind, as: SlotsSimEnsured.self) else { Issue.record("no error document"); return }
        #expect(error.code == .ownedElsewhere && error.udid == "OLD" && error.owner == other.path)
        let unknown = try await fixture.run(["ensure", "--json", "--private", "--type", "iPhone 1", "--worktree", fixture.worktree.path])
        guard case .error(let typeError) = fixture.decode(unknown.job, SlotsSimEnsured.kind, as: SlotsSimEnsured.self) else { Issue.record("no error document"); return }
        #expect(typeError.code == .failed && typeError.message == "no simulator device type named 'iPhone 1'; device types: iPhone 17")
        let missing = try await fixture.run(["ensure", "--json", "--private", "--worktree", fixture.box.dir.appending(path: "typo").path])
        guard case .error(let worktreeError) = fixture.decode(missing.job, SlotsSimEnsured.kind, as: SlotsSimEnsured.self) else { Issue.record("no error document"); return }
        #expect(worktreeError.message.contains("is not a directory"))
    }

    /// The default type needs a device list with an iPhone runtime; neither is a usage error.
    @Test func ensureWithoutATypeNeedsAListAndAnIPhoneRuntime() async throws {
        let fixture = try Fixture()
        let args = ["ensure", "--json", "--private", "--worktree", fixture.worktree.path]
        try fixture.touch("list-fails")
        let failed = try await fixture.run(args)
        #expect(failed.status == 1)
        guard case .error(let listError) = fixture.decode(failed.job, SlotsSimEnsured.kind, as: SlotsSimEnsured.self) else { Issue.record("no error document"); return }
        #expect(listError.code == .failed && listError.message.contains("xcrun simctl list failed"))
        try FileManager.default.removeItem(at: fixture.sims.appending(path: "list-fails"))
        try fixture.touch("list.json", #"{"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],"runtimes":[],"devices":{},"pairs":{}}"#)
        let none = try await fixture.run(args)
        guard case .error(let runtimeError) = fixture.decode(none.job, SlotsSimEnsured.kind, as: SlotsSimEnsured.self) else { Issue.record("no error document"); return }
        #expect(runtimeError.code == .failed && runtimeError.message.contains("no available iOS runtime supports an iPhone"))
        #expect(!fixture.calls.contains { $0.hasPrefix("simctl create") })
    }

    @Test func anImportIntoAnUnwritableRegistryIsARegistryError() async throws {
        let fixture = try Fixture()
        let source = try fixture.box.makeDir("shared/v1")
        try SimRegistry(root: source).register(udid: "MINE", worktree: fixture.worktree.path, name: "ptr-a")
        let lock = fixture.box.store.root.appending(path: ".sims.lock")
        try? FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        let result = try await fixture.run(["import", "--json", "--from", source.path, "--inside", fixture.worktree.path])
        #expect(result.status == 1)
        guard case .error(let error) = fixture.decode(result.job, SlotsSimImported.kind, as: SlotsSimImported.self) else { Issue.record("no error document"); return }
        #expect(error.code == .registry)
    }

    @Test func ensurePrivateWaitsForTheSecondNameTooAndGivesUpWith75() async throws {
        let fixture = try Fixture()
        let names = SimDestination.privateNames(prefix: "ptr-", label: "proj-wt", name: "iPhone 17", worktree: fixture.worktree.path)
        let fd = try fixture.holdEnsureLock(names[1])
        defer { close(fd) }
        let result = try await fixture.run(
            ["ensure", "--json", "--private", "--label", "proj-wt", "--type", "iPhone 17", "--worktree", fixture.worktree.path],
            env: ["XCSLOT_SIM_ENSURE_WAIT": "0"])
        #expect(result.status == 75)
        guard case .error(let error) = fixture.decode(result.job, SlotsSimEnsured.kind, as: SlotsSimEnsured.self) else { Issue.record("no error document"); return }
        #expect(error.code == .gaveUp && error.message.contains(names[1]))
        #expect(!fixture.calls.contains { $0.contains("create") })
    }

    // MARK: Xcodes (#1065)

    /// Two Xcodes with different SDKs, one checkout: each gets a sim it can run under the one private name, switching back
    /// reuses it, and deleting the checkout's sims removes both.
    @Test func twoXcodesGetASimEachUnderOneNameAndADeleteRemovesBoth() async throws {
        let fixture = try Fixture()
        let xcode26 = try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-26", ios: "26.4").path
        let xcode27 = try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27", ios: "27.2").path
        let name = "ptr-proj-wt-iPhone 17"
        let args = ["ensure", "--json", "--private", "--label", "proj-wt", "--type", "iPhone 17", "--worktree", fixture.worktree.path]
        try fixture.setRuntimes([])
        try fixture.touch("new-udid", "ON-27\n")
        let newer = try await fixture.run(args, env: ["DEVELOPER_DIR": xcode27])
        #expect(fixture.decode(newer.job, SlotsSimEnsured.kind) == .value(SlotsSimEnsured(udid: "ON-27", name: name, created: true)))
        #expect(fixture.calls.last == "simctl create \(name) type-17 rt-27")
        try fixture.setRuntimes([("ON-27", name, "rt-27")])
        try fixture.touch("new-udid", "ON-26\n")
        let older = try await fixture.run(args, env: ["DEVELOPER_DIR": xcode26])
        #expect(fixture.decode(older.job, SlotsSimEnsured.kind) == .value(SlotsSimEnsured(udid: "ON-26", name: name, created: true)))
        #expect(fixture.calls.last == "simctl create \(name) type-17 rt-26")
        try fixture.setRuntimes([("ON-27", name, "rt-27"), ("ON-26", name, "rt-26")])
        for (xcode, udid) in [(xcode27, "ON-27"), (xcode26, "ON-26")] {
            let back = try await fixture.run(args, env: ["DEVELOPER_DIR": xcode])
            #expect(fixture.decode(back.job, SlotsSimEnsured.kind) == .value(SlotsSimEnsured(udid: udid, name: name, created: false)))
        }
        #expect(fixture.calls.filter { $0.hasPrefix("simctl create") }.count == 2)
        #expect(try fixture.registry.entries().map { "\($0.udid) \($0.name ?? "-") \($0.runtime ?? "-")" }.sorted()
            == ["ON-26 \(name) rt-26", "ON-27 \(name) rt-27"])
        let deleted = try await fixture.run(["delete", "--json", "--inside", fixture.worktree.path])
        #expect(fixture.decode(deleted.job, SlotsSimChanges.kind, as: SlotsSimChanges.self).value?.deleted.sorted() == ["ON-26", "ON-27"])
        #expect(try fixture.registry.entries().isEmpty)
    }

    /// The checkout's `.xcode-version` is the Xcode its builds get (the shims apply it), so ensure picks for it too;
    /// an explicit `DEVELOPER_DIR` still wins.
    @Test func ensureHonoursTheCheckoutsXcodeVersionUnlessDeveloperDirIsSet() async throws {
        let fixture = try Fixture()
        let apps = try fixture.box.makeDir("apps")
        _ = try XcodeFixtures(dir: fixture.box.dir).app("Xcode-26.app", folder: "apps", version: "26.4", build: "26E100")
        _ = try SimRuntimeSupportTests.makeXcode(in: apps, "Xcode-26", ios: "26.4")
        let xcode27 = try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27", ios: "27.2").path
        _ = try fixture.box.makeDir("wt/.git")
        try "26.4\n".write(to: fixture.worktree.appending(path: ".xcode-version"), atomically: true, encoding: .utf8)
        try fixture.setRuntimes([])
        let args = ["ensure", "--json", "--private", "--label", "proj-wt", "--type", "iPhone 17", "--worktree", fixture.worktree.path]
        let pinned = try await fixture.run(args, env: ["XCSLOT_XCODE_DIRS": apps.path, "DEVELOPER_DIR": ""])
        #expect(pinned.status == 0, "\(pinned.job.stderr)")
        #expect(fixture.calls.last == "simctl create ptr-proj-wt-iPhone 17 type-17 rt-26")
        _ = try await fixture.run(args, env: ["XCSLOT_XCODE_DIRS": apps.path, "DEVELOPER_DIR": xcode27])
        #expect(fixture.calls.last == "simctl create ptr-proj-wt-iPhone 17 type-17 rt-27")
    }

    @Test func expireDeletesEveryRuntimesEntryOfAName() async throws {
        let fixture = try Fixture()
        try fixture.setRuntimes([("ON-27", "ptr-a", "rt-27"), ("ON-26", "ptr-a", "rt-26")])
        try fixture.registry.register(udid: "ON-27", worktree: fixture.worktree.path, name: "ptr-a", runtime: "rt-27", now: Self.old)
        try fixture.registry.register(udid: "ON-26", worktree: fixture.worktree.path, name: "ptr-a", runtime: "rt-26", now: Self.old)
        let result = try await fixture.run(["expire", "--json", "--delete-expired"])
        #expect(fixture.decode(result.job, SlotsSimChanges.kind, as: SlotsSimChanges.self).value?.deleted.sorted() == ["ON-26", "ON-27"])
        #expect(try fixture.registry.entries().isEmpty)
    }

    /// An entry written before #1065 has no runtime: a use records the one `simctl` lists it under.
    @Test func anOlderEntryGetsTheRuntimeItIsListedUnder() async throws {
        let fixture = try Fixture()
        let name = "ptr-proj-wt-iPhone 17"
        try fixture.setRuntimes([("OLD", name, "rt-27")])
        try fixture.register("OLD", name: name)
        #expect(try fixture.registry.entries().first?.runtime == nil)
        let xcode27 = try SimRuntimeSupportTests.makeXcode(in: fixture.box.dir, "Xcode-27", ios: "27.2").path
        let result = try await fixture.run(
            ["ensure", "--json", "--private", "--label", "proj-wt", "--type", "iPhone 17", "--worktree", fixture.worktree.path],
            env: ["DEVELOPER_DIR": xcode27])
        #expect(fixture.decode(result.job, SlotsSimEnsured.kind) == .value(SlotsSimEnsured(udid: "OLD", name: name, created: false)))
        #expect(try fixture.registry.entries().first?.runtime == "rt-27")
    }

    // MARK: delete

    @Test func deleteByUDIDInsideAndGone() async throws {
        let fixture = try Fixture()
        let nested = try fixture.box.makeDir("wt/nested")
        let sibling = try fixture.box.makeDir("wt2")
        try fixture.register("A", name: nil)
        try fixture.register("N", name: nil, worktree: nested.path)
        try fixture.register("S", name: nil, worktree: sibling.path)
        try fixture.register("G", name: nil, worktree: fixture.box.dir.appending(path: "gone").path)
        try fixture.register("F", name: nil, worktree: sibling.path)
        // A worktree on a volume that isn't mounted may come back with the disk: never gone.
        try fixture.register("V", name: nil, worktree: "/Volumes/xcslot-unmounted-\(UUID().uuidString)/wt")
        try fixture.touch("delete-fails-F", "simctl delete exploded")
        try fixture.touch("delete-fails-N", "Invalid device: N")
        let byUDID = try await fixture.run(["delete", "--json", "--udid", "S", "--udid", "F", "--udid", "NOT-OURS"])
        #expect(byUDID.status == 1, "a failed delete")
        guard case .value(let changes) = fixture.decode(byUDID.job, SlotsSimChanges.kind, as: SlotsSimChanges.self) else { Issue.record("no document"); return }
        #expect(changes.deleted == ["S"] && changes.skipped == ["NOT-OURS"])
        #expect(changes.failed.map(\.udid) == ["F"] && changes.failed.first?.message.contains("simctl delete exploded") == true)
        #expect(!fixture.calls.contains("simctl delete NOT-OURS"), "never a simulator xcslot didn't register")
        let inside = try await fixture.run(["delete", "--json", "--inside", fixture.worktree.path])
        #expect(inside.status == 0)
        #expect(fixture.decode(inside.job, SlotsSimChanges.kind) == .value(SlotsSimChanges(deleted: ["A", "N"])), "Invalid device = gone")
        let gone = try await fixture.run(["delete", "--json", "--gone"])
        #expect(fixture.decode(gone.job, SlotsSimChanges.kind) == .value(SlotsSimChanges(deleted: ["G"])))
        #expect(try fixture.registry.entries().map(\.udid) == ["F", "V"], "a failed delete keeps its entry")
    }

    // MARK: expire

    @Test func expireTouchesBootedDeletesExpiredAndShutsDown() async throws {
        let fixture = try Fixture(devices: [
            ("OFF", "ptr-a", "Shutdown"), ("ON", "ptr-b", "Booted"), ("SCRIPT", "mine", "Shutdown"), ("IDLE", "ptr-c", "Booted"),
        ])
        try fixture.register("OFF", name: "ptr-a")
        try fixture.register("ON", name: "ptr-b")
        try fixture.register("SCRIPT", name: "mine")
        try fixture.register("IDLE", name: "ptr-c", at: Date())
        let result = try await fixture.run(["expire", "--json", "--delete-expired", "--shutdown", "IDLE", "--shutdown", "SCRIPT-UNKNOWN"])
        #expect(result.status == 0)
        guard case .value(let changes) = fixture.decode(result.job, SlotsSimChanges.kind, as: SlotsSimChanges.self) else { Issue.record("no document"); return }
        #expect(changes.deleted == ["OFF"])
        #expect(changes.touched == ["ON"], "a booted private one is recorded, the fresh one isn't")
        #expect(changes.shutDown == ["IDLE"])
        #expect(changes.skipped == ["SCRIPT-UNKNOWN"], "only registered simulators are shut down")
        #expect(fixture.calls.contains("simctl delete OFF") && fixture.calls.contains("simctl shutdown IDLE"))
        #expect(try fixture.registry.entries().map(\.udid).sorted() == ["IDLE", "ON", "SCRIPT"])
        let on = try #require(try fixture.registry.entries().first { $0.udid == "ON" }?.lastUsed)
        #expect(Date().timeIntervalSince(on) < 60)
    }

    @Test func expireSkipsWhatIsLockedLeasedOrNoLongerDue() async throws {
        let fixture = try Fixture(devices: [("LOCKED", "ptr-a", "Shutdown"), ("LEASED", "ptr-b", "Shutdown"), ("OFF", "ptr-c", "Shutdown")])
        try fixture.register("LOCKED", name: "ptr-a")
        try fixture.register("LEASED", name: "ptr-b")
        try fixture.register("OFF", name: "ptr-c")
        let lock = try fixture.holdEnsureLock("ptr-a")
        defer { close(lock) }
        let lease = try fixture.holdLease("LEASED")
        defer { close(lease) }
        let result = try await fixture.run(["expire", "--json", "--delete", "LOCKED", "--delete", "LEASED", "--shutdown", "OFF"])
        #expect(result.status == 0)
        guard case .value(let changes) = fixture.decode(result.job, SlotsSimChanges.kind, as: SlotsSimChanges.self) else { Issue.record("no document"); return }
        #expect(changes.deleted.isEmpty && changes.shutDown.isEmpty)
        #expect(changes.skipped.sorted() == ["LEASED", "LOCKED", "OFF"], "busy name, leased device, not booted")
        #expect(!fixture.calls.contains { $0.hasPrefix("simctl delete") || $0.hasPrefix("simctl shutdown") })
        #expect(try fixture.registry.entries().count == 3)
    }

    @Test func expireFailuresAndAnUnreadableList() async throws {
        let fixture = try Fixture(devices: [("OFF", "ptr-a", "Shutdown"), ("ON", "ptr-b", "Booted")])
        try fixture.register("OFF", name: "ptr-a")
        try fixture.register("ON", name: "ptr-b", at: Date())
        try fixture.touch("delete-fails-OFF", "busy")
        try fixture.touch("shutdown-fails")
        let failed = try await fixture.run(["expire", "--json", "--delete-expired", "--shutdown", "ON"])
        #expect(failed.status == 1)
        guard case .value(let changes) = fixture.decode(failed.job, SlotsSimChanges.kind, as: SlotsSimChanges.self) else { Issue.record("no document"); return }
        #expect(changes.failed.map(\.udid).sorted() == ["OFF", "ON"])
        #expect(try fixture.registry.entries().count == 2)
        try fixture.touch("list-fails")
        let unlisted = try await fixture.run(["expire", "--json", "--delete-expired"])
        #expect(unlisted.status == 1)
        guard case .error(let error) = fixture.decode(unlisted.job, SlotsSimChanges.kind, as: SlotsSimChanges.self) else { Issue.record("no error document"); return }
        #expect(error.code == .failed)
    }

    // MARK: import

    @Test func importAddsTheCheckoutsEntriesOnce() async throws {
        let fixture = try Fixture()
        let source = try fixture.box.makeDir("shared/v1")
        let other = try fixture.box.makeDir("elsewhere")
        let nested = try fixture.box.makeDir("wt/nested")
        try SimRegistry(root: source).register(udid: "MINE", worktree: nested.path, name: "ptr-a")
        try SimRegistry(root: source).register(udid: "THEIRS", worktree: other.path, name: "ptr-b")
        try SimRegistry(root: source).register(udid: "SIBLING", worktree: fixture.worktree.path + "2", name: "ptr-c")
        let args = ["import", "--json", "--from", source.path, "--inside", fixture.worktree.path]
        let first = try await fixture.run(args)
        #expect(first.status == 0)
        #expect(fixture.decode(first.job, SlotsSimImported.kind) == .value(SlotsSimImported(added: 1)))
        #expect(try fixture.registry.entries().map(\.udid) == ["MINE"])
        #expect(try SimRegistry(root: source).entries().count == 3, "the source is only read")
        let again = try await fixture.run(args)
        #expect(fixture.decode(again.job, SlotsSimImported.kind) == .value(SlotsSimImported(added: 0)))
        let itself = try await fixture.run(["import", "--json", "--from", fixture.box.store.root.path, "--inside", "/"])
        #expect(fixture.decode(itself.job, SlotsSimImported.kind) == .value(SlotsSimImported(added: 0)))
    }
}

private extension SlotsSimReply {
    var value: Document? {
        if case .value(let document) = self { return document }
        return nil
    }
}
