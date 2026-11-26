import Darwin
import Foundation
import Slots
import Testing

/// `xcslot sim ensure` end to end over a fake `xcrun` (`XCSLOT_XCRUN`). The fake lives at one fixed temp path shared by
/// every run (Gatekeeper scans each new executable; rewritten, via rename, only when its text changes) and reads its
/// behaviour from `FAKE_SIM_DIR`: `simctl list -j` prints `list.json`; `simctl create` prints `new-udid` (or fails when
/// `create-fails` exists); every call appends to `log`.
@Suite(.timeLimit(.minutes(1))) struct SimEnsureCLITests {
    static let fakeXcrun: String = {
        let script = """
            #!/bin/sh
            echo "$*" >> "$FAKE_SIM_DIR/log"
            case "$2" in
              list)
                if [ -e "$FAKE_SIM_DIR/list-hangs" ]; then exec sleep 20; fi
                cat "$FAKE_SIM_DIR/list.json" ;;
              create)
                if [ -e "$FAKE_SIM_DIR/create-fails" ]; then echo "simctl create exploded" >&2; exit 3; fi
                cat "$FAKE_SIM_DIR/new-udid" ;;
              delete) exit 0 ;;
              *) exit 1 ;;
            esac

            """
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-fake-xcrun-v2")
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

    struct Fixture {
        let box: CLISandbox
        let sims: URL
        let worktree: URL

        init(devices: String = "{}") throws {
            box = try CLISandbox()
            sims = try box.makeDir("sims")
            worktree = try box.makeDir("wt")
            try Data("""
            {"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],
             "runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"type-17"}]}],
             "devices":\(devices),"pairs":{}}
            """.utf8).write(to: sims.appending(path: "list.json"))
            try Data("NEW-UDID\n".utf8).write(to: sims.appending(path: "new-udid"))
        }

        func ensure(_ extra: [String] = []) async throws -> (status: Int32?, job: CLIJob) {
            try await box.run(
                ["sim", "ensure", "--name", "ptr-4-iPhone", "--type", "iPhone 17", "--worktree", worktree.path] + extra,
                env: ["XCSLOT_XCRUN": SimEnsureCLITests.fakeXcrun, "FAKE_SIM_DIR": sims.path])
        }

        var calls: [String] {
            ((try? String(contentsOf: sims.appending(path: "log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        func registry() throws -> [SimRegistry.Entry] { try SlotStore(root: box.home.appending(path: "v1")).sims.entries() }
    }

    @Test func missingIsCreatedRegisteredAndPrunes() async throws {
        let fixture = try Fixture()
        // A registered simulator of a gone worktree: the prune after a create deletes it.
        let gone = fixture.box.dir.appending(path: "gone").path
        try SlotStore(root: fixture.box.home.appending(path: "v1")).sims.register(udid: "U-GONE", worktree: gone)
        let result = try await fixture.ensure()
        #expect(result.status == 0)
        #expect(result.job.stdout == "NEW-UDID\n", "stdout is the UDID alone")
        #expect(result.job.stderr.contains("creating ptr-4-iPhone (iPhone 17, iOS 27.0)"))
        #expect(fixture.calls == ["simctl list -j", "simctl create ptr-4-iPhone type-17 rt-27", "simctl delete U-GONE"])
        #expect(try fixture.registry().map(\.udid) == ["NEW-UDID"])
        #expect(try fixture.registry().first?.worktree == fixture.worktree.path)
    }

    @Test func existingIsReusedWithoutCreate() async throws {
        let fixture = try Fixture(devices: #"{"rt-27":[{"name":"ptr-4-iPhone","udid":"OLD","isAvailable":true}]}"#)
        let result = try await fixture.ensure()
        #expect(result.status == 0)
        #expect(result.job.stdout == "OLD\n")
        #expect(fixture.calls == ["simctl list -j"])
        #expect(try fixture.registry().map(\.udid) == ["OLD"], "registered to this worktree")
        // Again: registered here already, still no create.
        let again = try await fixture.ensure()
        #expect(again.status == 0 && again.job.stdout == "OLD\n")
        #expect(fixture.calls == ["simctl list -j", "simctl list -j"])
    }

    @Test func ownedByAnotherLiveWorktreeIsRefused() async throws {
        let fixture = try Fixture(devices: #"{"rt-27":[{"name":"ptr-4-iPhone","udid":"OLD","isAvailable":true}]}"#)
        let other = try fixture.box.makeDir("other")
        try SlotStore(root: fixture.box.home.appending(path: "v1")).sims.register(udid: "OLD", worktree: other.path)
        let result = try await fixture.ensure()
        #expect(result.status == 1)
        #expect(result.job.stdout.isEmpty)
        #expect(result.job.stderr.contains("belongs to \(other.path)"))
        #expect(try fixture.registry().first?.worktree == other.path)
    }

    @Test func failedCreateRegistersNothing() async throws {
        let fixture = try Fixture()
        FileManager.default.createFile(atPath: fixture.sims.appending(path: "create-fails").path, contents: nil)
        let result = try await fixture.ensure()
        #expect(result.status == 1)
        #expect(result.job.stdout.isEmpty)
        #expect(result.job.stderr.contains("simctl create exploded"))
        #expect(try fixture.registry().isEmpty)
    }

    @Test func unknownTypeAndUnreadableListFail() async throws {
        let fixture = try Fixture()
        let unknown = try await fixture.box.run(
            ["sim", "ensure", "--name", "n", "--type", "iPhone 1"],
            env: ["XCSLOT_XCRUN": Self.fakeXcrun, "FAKE_SIM_DIR": fixture.sims.path])
        #expect(unknown.status == 1)
        #expect(unknown.job.stderr.contains("no simulator device type named 'iPhone 1'"))
        try Data("garbage".utf8).write(to: fixture.sims.appending(path: "list.json"))
        let garbage = try await fixture.ensure()
        #expect(garbage.status == 1)
        #expect(garbage.job.stderr.contains("simctl list"))
        #expect(!fixture.calls.contains { $0.hasPrefix("simctl create") })
    }

    @Test func unusableStoreFailsOpen() async throws {
        let fixture = try Fixture()
        // XCSLOT_HOME is a regular file: no lock, no registry; the simulator is still created and printed.
        let file = fixture.box.dir.appending(path: "not-a-dir")
        try Data().write(to: file)
        let result = try await fixture.box.run(
            ["sim", "ensure", "--name", "ptr-4-iPhone", "--type", "iPhone 17", "--worktree", fixture.worktree.path],
            env: ["XCSLOT_XCRUN": Self.fakeXcrun, "FAKE_SIM_DIR": fixture.sims.path, "XCSLOT_HOME": file.path])
        #expect(result.status == 0)
        #expect(result.job.stdout == "NEW-UDID\n")
        #expect(result.job.stderr.contains("simulator lock unavailable"))
        #expect(result.job.stderr.contains("could not register ptr-4-iPhone (NEW-UDID)"))
    }

    @Test func missingXcrunFails() async throws {
        let fixture = try Fixture()
        let missing = fixture.box.dir.appending(path: "no-xcrun").path
        let result = try await fixture.box.run(["sim", "ensure", "--name", "n", "--type", "t"], env: ["XCSLOT_XCRUN": missing])
        #expect(result.status == 1)
        #expect(result.job.stdout.isEmpty)
        #expect(result.job.stderr.contains("xcrun simctl list failed (\(missing):"))
    }

    @Test func missingWorktreeIsRefused() async throws {
        let fixture = try Fixture()
        let missing = fixture.box.dir.appending(path: "typo").path
        let result = try await fixture.box.run(
            ["sim", "ensure", "--name", "ptr-4-iPhone", "--type", "iPhone 17", "--worktree", missing],
            env: ["XCSLOT_XCRUN": Self.fakeXcrun, "FAKE_SIM_DIR": fixture.sims.path])
        #expect(result.status == 1)
        #expect(result.job.stdout.isEmpty)
        #expect(result.job.stderr.contains("worktree \(missing) is not a directory"))
        #expect(fixture.calls.isEmpty, "no simctl call, nothing created")
    }

    @Test func heldLockGivesUpWith75() async throws {
        let fixture = try Fixture()
        // Another `sim ensure` of this name (here: this process) holds the lock; XCSLOT_SIM_ENSURE_WAIT=0 gives up at once.
        let root = fixture.box.home.appending(path: "v1")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = open(root.appending(path: SimEnsure.lockName(for: "ptr-4-iPhone")).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
        defer { close(fd) }
        let result = try await fixture.box.run(
            ["sim", "ensure", "--name", "ptr-4-iPhone", "--type", "iPhone 17", "--worktree", fixture.worktree.path],
            env: ["XCSLOT_XCRUN": Self.fakeXcrun, "FAKE_SIM_DIR": fixture.sims.path, "XCSLOT_SIM_ENSURE_WAIT": "0"])
        #expect(result.status == 75)
        #expect(result.job.stdout.isEmpty)
        #expect(result.job.stderr.contains("gave up waiting for another 'sim ensure' of ptr-4-iPhone"))
        #expect(fixture.calls.isEmpty)
    }

    @Test func usageErrorExits64() async throws {
        let box = try CLISandbox()
        #expect(try await box.run(["sim", "ensure", "--name", "n"]).status == 64)
    }
}
