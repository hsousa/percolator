import Darwin
import Foundation
import Slots
import Testing

extension CLISandbox {
    /// `<dir>/bin/xcodebuild`: a symlink to `/bin/sh` (a symlink reuses `sh`'s Gatekeeper scan; no new executable). Run
    /// as `xcodebuild -c '<script>' test -destination id=X`: sh runs the script, xcslot sees an xcodebuild test.
    func fakeXcodebuild() throws -> String {
        let bin = dir.appending(path: "bin")
        let link = bin.appending(path: "xcodebuild")
        if !FileManager.default.fileExists(atPath: link.path) {
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sh")
        }
        return link.path
    }

    /// `xcodebuild -c <script of shCommand> <action> -destination id=<udid>`; `shCommand` is a `["sh", "-c", script]`.
    func deviceRun(_ udid: String, _ shCommand: [String], action: String = "test") throws -> [String] {
        [try fakeXcodebuild(), "-c", shCommand[2], action, "-destination", "platform=iOS Simulator,id=\(udid)"]
    }
}

/// `xcslot run`/`shim` device leases (#487) end to end.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct DeviceLeaseCLITests {
    @Test func sameDeviceWaitsHoldingNoSlot() async throws {
        let box = try CLISandbox(budget: 2)
        let a = try box.launch(["run", "--"] + box.deviceRun("A", box.blocker("a")))
        #expect(await eventually { box.orderLines() == ["a-start"] })
        let b = try box.launch(["run", "--"] + box.deviceRun("a", box.marker("b")))
        #expect(await eventually { b.stderr.contains("xcslot: waiting for device A (held by ") }, "stderr: \(b.stderr)")
        #expect(b.stderr.contains("pid \(a.pid),"))
        #expect(box.tickets().count == 1, "the waiter holds no slot")
        try await Task.sleep(for: .milliseconds(500))
        #expect(box.orderLines() == ["a-start"])
        box.go("a")
        #expect(await a.wait() == 0)
        #expect(await b.wait() == 0)
        #expect(box.orderLines() == ["a-start", "a-end", "b"])
    }

    @Test func differentDevicesRunInParallel() async throws {
        let box = try CLISandbox(budget: 2)
        let a = try box.launch(["run", "--"] + box.deviceRun("A", box.blocker("a")))
        #expect(await eventually { box.orderLines() == ["a-start"] })
        #expect(try await box.run(["run", "--"] + box.deviceRun("B", box.marker("b"))).status == 0)
        #expect(box.orderLines() == ["a-start", "b"])
        box.go("a")
        #expect(await a.wait() == 0)
    }

    /// #1612: a run holds its device from before its slot wait; its claim says when it really started.
    @Test func theClaimSaysWhetherTheRunStillWaitsForItsSlot() async throws {
        let box = try CLISandbox(budget: 1)
        let first = try box.launch(["run", "--"] + box.blocker("slot"))
        #expect(await eventually { box.orderLines() == ["slot-start"] })
        let run = try box.launch(["run", "--"] + box.deviceRun("A", box.blocker("test")))
        let devices = box.store.devices
        #expect(await eventually { devices.holder(udid: "A")?.queued == true })
        box.go("slot")
        #expect(await eventually { box.orderLines().contains("test-start") })
        #expect(devices.holder(udid: "A")?.pid == run.pid && devices.holder(udid: "A")?.queued == nil)
        box.go("test")
        #expect(await first.wait() == 0)
        #expect(await run.wait() == 0)
    }

    @Test func killedHolderLetsTheWaiterProceed() async throws {
        let box = try CLISandbox(budget: 2)
        let holder = try box.launch(["run", "--"] + box.deviceRun("A", box.blocker("h")))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--"] + box.deviceRun("A", box.marker("w")))
        #expect(await eventually { waiter.stderr.contains("waiting for device A") })
        holder.signal(SIGKILL)
        #expect(await waiter.wait() == 0)
        #expect(box.orderLines() == ["h-start", "w"])
    }

    @Test func maxWaitGivesUpWithTheHolderAndStatusShowsTheWait() async throws {
        let box = try CLISandbox(budget: 2)
        let holder = try box.launch(["run", "--label", "holder-job", "--"] + box.deviceRun("A", box.blocker("h")))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--label", "waiter-job", "--max-wait", "4", "--"] + box.deviceRun("A", box.marker("w")))
        #expect(await eventually { waiter.stderr.contains("waiting for device A") })
        let status = try await box.run(["status"])
        let lines = status.job.stdout.split(separator: "\n").map(String.init)
        #expect(lines.contains("devices"), "status: \(status.job.stdout)")
        #expect(lines.contains { $0.contains("held") && $0.contains("A") && $0.contains("holder-job") && $0.contains("pid \(holder.pid)") })
        #expect(lines.contains { $0.contains("waiting") && $0.contains("A") && $0.contains("waiter-job") })
        let json = try await box.run(["status", "--json"])
        let object = try JSONSerialization.jsonObject(with: Data(json.job.stdout.utf8)) as? [String: Any]
        let devices = try #require(object?["devices"] as? [[String: Any]])
        #expect(devices.first?["udid"] as? String == "A")
        #expect((devices.first?["waiting"] as? [Any])?.count == 1)
        let quiet = try await box.run(["status", "--json", "--no-devices"])
        let unprobed = try JSONSerialization.jsonObject(with: Data(quiet.job.stdout.utf8)) as? [String: Any]
        #expect(quiet.status == 0, "stderr: \(quiet.job.stderr)")
        let unprobedDevices = unprobed?["devices"] as? [Any]
        #expect(unprobedDevices?.isEmpty ?? true)

        #expect(await waiter.wait() == 75)
        #expect(waiter.stderr.contains(#"xcslot: gave up after 4s waiting for device A (held by "#))
        #expect(waiter.stderr.contains(#""holder-job" pid \#(holder.pid)"#))
        #expect(!box.orderLines().contains("w"))
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(try await box.run(["status"]).job.stdout.contains("devices") == false, "nothing held or awaited")
    }

    @Test func nestedRunOnAHeldDevicePassesThrough() async throws {
        let box = try CLISandbox(budget: 1)
        let link = try box.fakeXcodebuild()
        let inner = "'\(box.binary)' run -- '\(link)' -c 'echo \"inner $XCSLOT_DEVICES\"' test -destination id=a"
        let (status, job) = try await box.run(["run", "--", link, "-c", inner, "test", "-destination", "id=A"], env: ["XCSLOT_MAX_WAIT": "2"])
        #expect(status == 0)
        #expect(job.stdout == "inner A\n")
        #expect(!job.stderr.contains("waiting"))
    }

    @Test func poolNestedRunStillLeasesItsDevice() async throws {
        let box = try CLISandbox(budget: 2)
        let link = try box.fakeXcodebuild()
        let inner = "'\(box.binary)' run -- '\(link)' -c 'echo \"inner $XCSLOT_DEVICES\"' test -destination id=B"
        let free = try await box.run(["run", "--", "sh", "-c", inner], env: ["XCSLOT_DEVICES": "Z"])
        #expect(free.status == 0)
        #expect(free.job.stdout == "inner B:Z\n", "spawned (not exec'd) holding B; stderr: \(free.job.stderr)")

        let holder = try box.launch(["run", "--"] + box.deviceRun("B", box.blocker("h")))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let busy = try await box.run(["run", "--", "sh", "-c", inner], env: ["XCSLOT_MAX_WAIT": "1"])
        #expect(busy.status == 75)
        #expect(busy.job.stderr.contains("waiting for device B"))
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test func shimLeasesTheDevice() async throws {
        let box = try CLISandbox(budget: 2)
        let link = try box.fakeXcodebuild()
        let path = URL(fileURLWithPath: link).deletingLastPathComponent().path + ":/usr/bin:/bin"
        let holder = try box.launch(["run", "--"] + box.deviceRun("A", box.blocker("h")))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        // Split (#1011): the build step needs no device and runs; the test step (`$2`) waits for it.
        let busy = try await box.run(
            ["shim", "xcodebuild", "--", "-c", "[ \"$2\" = build-for-testing ] || echo s >> '\(box.order.path)'", "test",
             "-destination", "id=A"],
            env: ["PATH": path, "XCSLOT_MAX_WAIT": "1"]
        )
        #expect(busy.status == 75)
        #expect(busy.job.stderr.contains("waiting for device A"))
        let refused = try await box.run(
            ["run", "--pool", "zzz", "--", box.binary, "shim", "xcodebuild", "--", "-c", "echo r", "test", "-destination", "id=A"],
            env: ["PATH": path, "XCSLOT_MAX_WAIT": "1"]
        )
        #expect(refused.status == 75, "a lock-order refusal still leases; stderr: \(refused.job.stderr)")
        #expect(refused.job.stderr.contains("waiting for device A"))
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(!box.orderLines().contains("s"))
    }

    @Test func topLevelHolderWaitingForASlotYieldsToANestedRunHoldingOne() async throws {
        let box = try CLISandbox(budget: 1)
        let link = try box.fakeXcodebuild()
        let order = box.order.path
        // B holds the only slot, then (on go-b) its script runs a nested device test on X.
        let script = "while [ ! -e '\(box.dir.path)/go-b' ]; do sleep 0.05; done; "
            + "'\(box.binary)' run -- '\(link)' -c 'echo b >> \(order)' test -destination id=X"
        let b = try box.launch(["run", "--", "sh", "-c", script], env: ["XCSLOT_MAX_WAIT": "30"])
        #expect(await eventually { box.tickets().count == 1 })
        // A leases X, then waits for the slot B holds.
        let a = try box.launch(["run", "--"] + box.deviceRun("X", box.marker("a")), env: ["XCSLOT_MAX_WAIT": "30"])
        #expect(await eventually { a.stderr.contains("waiting for xcode") })
        box.go("b")
        #expect(await b.wait() == 0, "B: \(b.stderr)")
        #expect(await a.wait() == 0, "A: \(a.stderr)")
        #expect(a.stderr.contains("xcslot: yielding device X to a run that holds a slot; waiting again"))
        #expect(box.orderLines() == ["b", "a"])
        // A's yielded ticket's timeline ends with `yielded` (no exit); its re-enqueued ticket gets its own, run to exit.
        let live = box.home.appending(path: "v1/live")
        let mine = ((try? FileManager.default.contentsOfDirectory(atPath: live.path)) ?? [])
            .filter { Timeline.parseDirectoryName($0)?.pid == a.pid }
            .map { TimelineReader(dir: live.appending(path: $0)) }
            .sorted { ($0.meta()?.seq ?? 0) < ($1.meta()?.seq ?? 0) }
        #expect(mine.count == 2)
        #expect(mine.first?.events().items.last?.kind == .yielded)
        #expect(mine.last?.events().items.last?.kind == .exit)
    }

    /// #815: a folder wait before a yield still counts once the re-enqueued ticket gets in with the folder free.
    @Test func aFolderWaitBeforeAYieldIsRecorded() async throws {
        let box = try CLISandbox(budget: 2)
        let link = try box.fakeXcodebuild()
        let folder = [BuildState.folderVariable: box.dir.appending(path: "f").path, "XCSLOT_MAX_WAIT": "30"]
        // B holds folder f, then (on go-b) its script runs a nested device test on X.
        let script = "while [ ! -e '\(box.dir.path)/go-b' ]; do sleep 0.05; done; "
            + "'\(box.binary)' run -- '\(link)' -c 'echo b >> \(box.order.path)' test -destination id=X"
        let b = try box.launch(["run", "--label", "b", "--", "sh", "-c", script], env: folder)
        #expect(await eventually { box.tickets().count == 1 })
        // A leases X, then waits for folder f.
        let a = try box.launch(["run", "--label", "a", "--"] + box.deviceRun("X", box.marker("a")), env: folder)
        #expect(await eventually { a.stderr.contains("xcslot: waiting: ") })
        box.go("b")
        #expect(await b.wait() == 0, "B: \(b.stderr)")
        #expect(await a.wait() == 0, "A: \(a.stderr)")
        #expect(a.stderr.contains("xcslot: yielding device X"))
        #expect(box.store.history.records().first { $0.label == "a" }?.folderWait == true)
    }

    @Test func shimRefusalRunsUnqueuedHoldingTheLease() async throws {
        let box = try CLISandbox()
        let link = try box.fakeXcodebuild()
        let path = URL(fileURLWithPath: link).deletingLastPathComponent().path + ":/usr/bin:/bin"
        let (status, job) = try await box.run(
            ["run", "--pool", "zzz", "--", box.binary, "shim", "xcodebuild", "--", "-c", #"echo "[$XCSLOT_DEVICES]""#, "test", "-destination", "id=A"],
            env: ["PATH": path]
        )
        #expect(status == 0)
        #expect(job.stdout == "[A]\n", "spawned holding A")
        #expect(job.stderr.contains("running xcodebuild unqueued"))
    }

    @Test func unusableStoreRunsWithoutTheLease() async throws {
        let box = try CLISandbox()
        FileManager.default.createFile(atPath: box.home.path, contents: Data("not a dir".utf8))
        let (status, job) = try await box.run(["run", "--"] + box.deviceRun("A", ["sh", "-c", #"echo "[$XCSLOT_DEVICES]"; exit 3"#]))
        #expect(status == 3)
        #expect(job.stdout == "[]\n")
        #expect(job.stderr.contains("xcslot: device lease unavailable ("))
        #expect(job.stderr.contains("), running without it"))
        #expect(job.stderr.contains("xcslot: queue unavailable ("))
    }

    @Test func queueFailureKeepsTheLease() async throws {
        let box = try CLISandbox()
        try FileManager.default.createDirectory(at: box.home.appending(path: "v1"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: box.home.appending(path: "v1/pools").path, contents: Data("not a dir".utf8))
        let (status, job) = try await box.run(["run", "--"] + box.deviceRun("A", ["sh", "-c", #"echo "[$XCSLOT_DEVICES]"; exit 3"#]))
        #expect(status == 3)
        #expect(job.stdout == "[A]\n", "fail-open spawns (exec would drop the lease)")
        #expect(job.stderr.contains("xcslot: queue unavailable ("))
    }

    @Test func spawnFailureWhileLeasedReleasesTheLease() async throws {
        let box = try CLISandbox()
        let missing = try box.makeDir("missing").appending(path: "xcodebuild")
        try FileManager.default.createSymbolicLink(atPath: missing.path, withDestinationPath: "/nonexistent/xcodebuild")
        let inner = "'\(box.binary)' run -- '\(missing.path)' test -destination id=A"
        let (status, job) = try await box.run(["run", "--", "sh", "-c", inner])
        #expect(status == 127, "stderr: \(job.stderr)")
        #expect(try await box.run(["run", "--no-wait", "--"] + box.deviceRun("A", box.marker("after"))).status == 0, "lease released")
    }

    @Test func disableAndBuildsSkipTheLease() async throws {
        let box = try CLISandbox(budget: 2)
        let holder = try box.launch(["run", "--"] + box.deviceRun("A", box.blocker("h")))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let disabled = try await box.run(["run", "--"] + box.deviceRun("A", box.marker("d")), env: ["XCSLOT_DISABLE": "1", "XCSLOT_MAX_WAIT": "1"])
        #expect(disabled.status == 0)
        let build = try await box.run(["run", "--"] + box.deviceRun("A", box.marker("b"), action: "build"), env: ["XCSLOT_MAX_WAIT": "1"])
        #expect(build.status == 0)
        let named = try await box.run(
            ["run", "--", try box.fakeXcodebuild(), "-c", "echo n >> '\(box.order.path)'", "test", "-destination", "platform=iOS Simulator,name=X"],
            env: ["XCSLOT_MAX_WAIT": "1"]
        )
        #expect(named.status == 0)
        #expect(box.orderLines() == ["h-start", "d", "b", "n"])
        box.go("h")
        #expect(await holder.wait() == 0)
    }
}
