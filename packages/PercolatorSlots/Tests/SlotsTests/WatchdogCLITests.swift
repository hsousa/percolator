import Darwin
import Foundation
import Slots
import SlotsClient
import Testing

/// End-to-end run cap / idle watchdog / kill / hang report (`xcslot` built by `swift test`). Short limits and test hooks:
/// `XCSLOT_ACTIVITY_INTERVAL=0.2`, `XCSLOT_KILL_GRACE=1`, `XCSLOT_SAMPLE` = a fake that writes `FAKE SAMPLE <pid>`.
/// Not serialized: every test has its own sandbox and only times its own children.
@Suite(.timeLimit(.minutes(1)))
struct WatchdogCLITests {
    /// Sandbox + watchdog test env.
    struct Fixture {
        let box: CLISandbox
        let env: [String: String]

        init(budget: Int = 1) throws {
            box = try CLISandbox(budget: budget)
            let fake = box.dir.appending(path: "fake-sample")
            try "#!/bin/sh\necho \"FAKE SAMPLE $1\" > \"$4\"\n".write(to: fake, atomically: true, encoding: .utf8)
            #expect(chmod(fake.path, 0o755) == 0)
            env = ["XCSLOT_ACTIVITY_INTERVAL": "0.2", "XCSLOT_KILL_GRACE": "1", "XCSLOT_SAMPLE": fake.path]
        }

        var hangsDir: URL { box.home.appending(path: "v1/hangs") }

        func hangFiles() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: hangsDir.path)) ?? []).sorted()
        }

        func file(_ name: String) -> String { box.dir.appending(path: name).path }

        func read(_ name: String) -> String {
            ((try? String(contentsOfFile: file(name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// `xcslot args` with stdout and stderr on one pipe (`… 2>&1 | cat`); its exit status goes to `name`.
        func launchPiped(_ args: [String], status name: String, env extra: [String: String] = [:]) throws -> CLIJob {
            try box.launch(
                args, launcher: ["/bin/sh", "-c", #"{ "$0" "$@"; echo $? > '\#(file(name))'; } 2>&1 | cat"#],
                env: env.merging(extra) { $1 }
            )
        }
    }

    static func isAlive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    // MARK: - Run cap

    @Test func maxRunKillsGroupAndOutOfGroupGrandchild() async throws {
        let fixture = try Fixture()
        let gpid = fixture.file("gpid")
        let script = #"perl -e 'setpgrp(0,0); sleep 1000' & echo $! > '\#(gpid)'; sleep 1000"#
        let start = Date()
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "1s", "--max-idle", "0", "--", "sh", "-c", script], env: fixture.env
        )
        #expect(status == 124)
        #expect(Date().timeIntervalSince(start) < TestTiming.prompt / .seconds(1), "capped at 1 s, not the 1000 s sleep")
        #expect(job.stderr.hasSuffix("xcslot: exceeded max run 1s, killed\n"), "stderr: \(job.stderr)")
        let grandchild = try #require(Int32(fixture.read("gpid")))
        #expect(await eventually { !Self.isAlive(grandchild) }, "the grandchild in its own group is killed too")
        #expect(fixture.box.tickets().isEmpty)
    }

    @Test func childIgnoringSIGTERMIsKilledAfterGrace() async throws {
        let fixture = try Fixture()
        let pidFile = fixture.file("pid")
        let script = #"$SIG{TERM} = "IGNORE"; open(F, ">", "\#(pidFile)"); print F $$; close F; sleep 1000"#
        let start = Date()
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "2s", "--max-idle", "0", "--", "perl", "-e", script], env: fixture.env
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(status == 124)
        #expect(elapsed >= 3 && elapsed < TestTiming.prompt / .seconds(1), "cap 2 s + grace 1 s, took \(elapsed) s")
        #expect(job.stderr.contains("xcslot: exceeded max run 2s, killed"))
        let child = try #require(Int32(fixture.read("pid")))
        #expect(!Self.isAlive(child))
    }

    @Test func stoppedChildIsStillKilledAndSlotFreed() async throws {
        let fixture = try Fixture()
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "1s", "--", "sh", "-c", "kill -STOP $$"], env: fixture.env
        )
        #expect(status == 124)
        #expect(job.stderr.contains("xcslot: exceeded max run 1s, killed"))
        #expect(fixture.box.tickets().isEmpty)
        let snapshot = try await fixture.box.run(["status", "--json"])
        let pools = try SlotsAPI.decoder().decode(SlotsStatus.self, from: Data(snapshot.job.stdout.utf8)).pools
        #expect(pools.allSatisfy { $0.running.isEmpty && $0.waiting.isEmpty })
        #expect(try await fixture.box.run(["run", "--no-wait", "--", "true"]).status == 0, "the next run is admitted")
    }

    @Test func zeroDisablesBothLimits() async throws {
        let fixture = try Fixture()
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "0", "--max-idle", "0", "--", "perl", "-e", "sleep 2"], env: fixture.env
        )
        #expect(status == 0)
        #expect(job.stderr.isEmpty)
        #expect(fixture.hangFiles().isEmpty)
    }

    // MARK: - Idle watchdog

    @Test func idleKillsSilentChildAndWritesHangReport() async throws {
        let fixture = try Fixture()
        let start = Date()
        let (status, job) = try await fixture.box.run(["run", "--max-idle", "2s", "--", "sleep", "1000"], env: fixture.env)
        let elapsed = Date().timeIntervalSince(start)
        #expect(status == 124)
        #expect(elapsed >= 2 && elapsed < TestTiming.prompt / .seconds(1), "idle 2 s, took \(elapsed) s")
        #expect(job.stderr.hasSuffix("xcslot: idle for 2s (no output, no CPU), killed\n"), "stderr: \(job.stderr)")
        let report = try #require(fixture.hangFiles().first)
        #expect(report.hasPrefix("xcode-1-\(job.pid)-") && report.hasSuffix(".txt"))
        #expect(job.stderr.contains(fixture.hangsDir.appending(path: report).path))
        #expect(job.stderr.contains("xcslot: xcode:1 idle for 2s (no output, no CPU); process tree before the kill:\n"))
        // Idle, not CPU-free to the hundredth: an exec can leave a sleeping child at 0.01 s (the CI runner, #1234).
        #expect(job.stderr.split(separator: "\n").contains { $0.contains("cpu 0.0") && $0.hasSuffix("sleep: sleep 1000") },
                "tree summary on stderr")
        let text = try String(contentsOf: fixture.hangsDir.appending(path: report), encoding: .utf8)
        #expect(text.contains("reason: xcslot: idle for 2s (no output, no CPU), killed"))
        #expect(text.contains("process tree:"))
        #expect(text.contains("sleep: sleep 1000"))
        #expect(text.contains("FAKE SAMPLE "))
        // No output at all: the sections are still there.
        #expect(text.contains("\(HangReport.unfinishedTestsHeading)\n  (none seen)\n"))
        #expect(text.contains("== last output (0 lines) ==\n(no output)\n"))
        #expect(!job.stderr.contains("tests started, not finished"))
        #expect(fixture.box.tickets().isEmpty)
    }

    @Test func hangReportNamesUnfinishedTestsFromPipe() async throws {
        let fixture = try Fixture()
        let script = #"$| = 1; print "\e[90m◇\e[0m Test done() started.\n◇ Test stuck() started.\n"; "#
            + #"print STDERR "✔ Test done() passed after 0.1 seconds.\n"; print "partial"; sleep 1000"#
        let job = try fixture.launchPiped(["run", "--max-idle", "2s", "--", "perl", "-e", script], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "124")
        #expect(job.stdout.contains("xcslot: tests started, not finished: stuck()\n"), "output: \(job.stdout)")
        let report = try #require(fixture.hangFiles().first)
        let text = try String(contentsOf: fixture.hangsDir.appending(path: report), encoding: .utf8)
        #expect(text.contains("\(HangReport.unfinishedTestsHeading)\n  stuck()\n\n"), "report: \(text)")
        #expect(text.contains("◇ Test stuck() started.\n✔ Test done() passed after 0.1 seconds.\npartial\n"), "ANSI stripped, partial line kept")
        #expect(!text.contains("\u{1B}"))
    }

    /// The first test time limit writes one stall report (#496) and the job runs on to its own exit status.
    @Test func aTimeLimitWritesOneStallReportWithoutAKill() async throws {
        let fixture = try Fixture()
        let script = #"$| = 1; print "◇ Test slow() started.\n✘ Test slow() recorded an issue at A.swift:1:1: Time limit was exceeded: 60.000 seconds\n"; "#
            + #"sleep 2; print "✘ Test other() recorded an issue at A.swift:2:1: Time limit was exceeded: 60.000 seconds\n"; sleep 1; exit 3"#
        let job = try fixture.launchPiped(["run", "--max-idle", "30s", "--", "perl", "-e", script], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "3", "not killed: the child's own status")
        let files = fixture.hangFiles()
        #expect(files.count == 1, "one stall report per run: \(files)")
        let report = try #require(files.first)
        #expect(report.hasPrefix("stall-xcode-1-") && report.hasSuffix(".txt"))
        #expect(job.stdout.contains("a test exceeded its time limit; stall report: \(fixture.hangsDir.appending(path: report).path)\n"), "output: \(job.stdout)")
        let text = try String(contentsOf: fixture.hangsDir.appending(path: report), encoding: .utf8)
        #expect(text.contains("reason: \(HangReport.stallReason)"))
        #expect(text.contains("\(HangReport.unfinishedTestsHeading)\n  slow()\n"))
        #expect(text.contains("FAKE SAMPLE "))
    }

    /// A stall report that can't be written (`hangs` is a file) is named as such and the job still runs to its status.
    @Test func anUnwritableStallReportIsReportedAndTheJobRunsOn() async throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.hangsDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: fixture.hangsDir)
        let script = #"$| = 1; print "✘ Test slow() recorded an issue at A.swift:1:1: Time limit was exceeded: 60.000 seconds\n"; sleep 2; exit 3"#
        let job = try fixture.launchPiped(["run", "--max-idle", "30s", "--", "perl", "-e", script], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "3")
        #expect(job.stdout.contains("xcslot: stall report not written ("), "output: \(job.stdout)")
    }

    /// stdout a regular file (read back, not relayed): its tail still shows the time limit.
    @Test func aTimeLimitInRegularFileOutputWritesAStallReport() async throws {
        let fixture = try Fixture()
        let script = #"$| = 1; print "✘ Test slow() recorded an issue at A.swift:1:1: Time limit was exceeded: 60.000 seconds\n"; sleep 2; exit 3"#
        let (status, _) = try await fixture.box.run(["run", "--max-idle", "30s", "--", "perl", "-e", script], env: fixture.env)
        #expect(status == 3)
        #expect(fixture.hangFiles().count == 1 && fixture.hangFiles().allSatisfy { $0.hasPrefix("stall-") }, "\(fixture.hangFiles())")
    }

    @Test func capOnlyRunReadsTailOfRegularFileOutput() async throws {
        let fixture = try Fixture()
        // stdout is a regular file here: read back at capture (cap-only: no interposition).
        let script = #"$| = 1; print "x" x 70000, "\n"; print "Test Case '-[M.C testHang]' started.\n"; sleep 1000"#
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "1s", "--max-idle", "0", "--", "perl", "-e", script], env: fixture.env
        )
        #expect(status == 124)
        #expect(job.stderr.contains("xcslot: tests started, not finished: -[M.C testHang]\n"), "stderr: \(job.stderr)")
        let report = try #require(fixture.hangFiles().first)
        let text = try String(contentsOf: fixture.hangsDir.appending(path: report), encoding: .utf8)
        #expect(text.contains("== last output (1 lines) ==\nTest Case '-[M.C testHang]' started.\n"), "the cut-off first line is skipped")
    }

    @Test func appendedFileOutputReportsOnlyThisRunsTests() async throws {
        let fixture = try Fixture()
        // stdout = a log opened for append that already holds an earlier run's unfinished tests.
        let log = fixture.file("appended.log")
        try "Test Case '-[M.C testOld]' started.\n◇ Test old() started.\n".write(toFile: log, atomically: true, encoding: .utf8)
        let script = #"$| = 1; print "Test Case '-[M.C testNew]' started.\n"; sleep 1000"#
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "1s", "--max-idle", "0", "--", "perl", "-e", script],
            launcher: ["/bin/sh", "-c", #"exec "$0" "$@" >> '\#(log)'"#], env: fixture.env
        )
        #expect(status == 124)
        #expect(job.stderr.contains("xcslot: tests started, not finished: -[M.C testNew]\n"), "stderr: \(job.stderr)")
        let report = try #require(fixture.hangFiles().first)
        let text = try String(contentsOf: fixture.hangsDir.appending(path: report), encoding: .utf8)
        #expect(text.contains("\(HangReport.unfinishedTestsHeading)\n  -[M.C testNew]\n\n"), "report: \(text)")
        #expect(!text.contains("testOld") && !text.contains("old()"), "the earlier lines are not this run's")
        #expect(text.contains("== last output (1 lines) ==\nTest Case '-[M.C testNew]' started.\n"), "no line cut at the start size")
    }

    @Test func idleSparesChildPrintingEverySecond() async throws {
        let fixture = try Fixture()
        // perl: no forks, so only the output (a regular file here) shows activity.
        let (status, job) = try await fixture.box.run(
            ["run", "--max-idle", "2s", "--", "perl", "-e", #"$| = 1; for (1..4) { print "tick\n"; sleep 1 }"#], env: fixture.env
        )
        #expect(status == 0, "stderr: \(job.stderr)")
        #expect(job.stdout == String(repeating: "tick\n", count: 4))
    }

    @Test func idleSparesSilentCPUBurner() async throws {
        let fixture = try Fixture()
        let (status, job) = try await fixture.box.run(
            ["run", "--max-idle", "2s", "--", "perl", "-e", "my $end = time + 4; my $n = 0; $n++ while time < $end"], env: fixture.env
        )
        #expect(status == 0, "stderr: \(job.stderr)")
        #expect(job.stderr.isEmpty)
    }

    @Test func idleSparesChildWritingToPipe() async throws {
        let fixture = try Fixture()
        let job = try fixture.launchPiped(
            ["run", "--max-idle", "2s", "--", "perl", "-e", #"$| = 1; for (1..4) { print "tick\n"; sleep 1 }"#], status: "status"
        )
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "0", "output: \(job.stdout)")
        #expect(job.stdout == String(repeating: "tick\n", count: 4))
    }

    @Test func idleKillsSilentChildOnPipe() async throws {
        let fixture = try Fixture()
        let job = try fixture.launchPiped(["run", "--max-idle", "2s", "--", "sleep", "1000"], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "124")
        #expect(job.stdout.contains("xcslot: idle for 2s (no output, no CPU), killed"))
    }

    // MARK: - Output interposition

    @Test func interposedOutputIsIntactAndOrdered() async throws {
        let fixture = try Fixture()
        // ~1.1 MiB, stdout and stderr alternating, both unbuffered, onto one pipe.
        let script = #"$| = 1; for my $i (1..20000) { my $fh = $i % 2 ? *STDOUT : *STDERR; "#
            + #"printf $fh "%s%06d %s\n", ($i % 2 ? "o" : "e"), $i, "x" x 48 }"#
        let job = try fixture.launchPiped(["run", "--max-idle", "2s", "--", "perl", "-e", script], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "0")
        let expected = (1...20000).map { i in (i % 2 == 1 ? "o" : "e") + String(format: "%06d ", i) + String(repeating: "x", count: 48) + "\n" }
            .joined()
        let output = job.stdout
        #expect(output.utf8.count == expected.utf8.count)
        #expect(output == expected)
    }

    @Test func interpositionOnlyWhenIdleWatchdogIsOn() async throws {
        let fixture = try Fixture()
        // The child compares its stdout's inode with the one xcslot was started with (the outer pipe).
        let probe = #"exec 3>&1; inode=$(stat -L -f %i /dev/fd/3); if [ "$inode" = "$OUTER" ]; then echo same; else echo different; fi"#
        func run(_ limits: [String], _ name: String) async throws -> String {
            let job = try fixture.box.launch(
                ["run"] + limits + ["--", "sh", "-c", probe],
                launcher: ["/bin/sh", "-c", #"{ exec 3>&1; OUTER=$(stat -L -f %i /dev/fd/3); export OUTER; "$0" "$@" 3>&-; echo $? > '\#(fixture.file(name))'; } | cat"#],
                env: fixture.env
            )
            #expect(await job.wait() == 0)
            #expect(fixture.read(name) == "0")
            return job.stdout
        }
        #expect(try await run(["--max-run", "0", "--max-idle", "0"], "off") == "same\n")
        #expect(try await run(["--max-run", "60m", "--max-idle", "0"], "cap") == "same\n")
        #expect(try await run(["--max-idle", "2s"], "idle") == "different\n")
    }

    // MARK: - Post-kill output bounds, exit status, status text, stale temps

    @Test func killWithStalledConsumerExitsPromptlyAndFreesTicket() async throws {
        let fixture = try Fixture()
        let statusFile = fixture.file("status")
        let errFile = fixture.file("stderr")
        let script = #"{ "$0" "$@" 2>'\#(errFile)'; echo $? > '\#(statusFile)'; } | sleep 60"#
        let start = Date()
        let job = try fixture.box.launch(
            ["run", "--max-idle", "2s", "--", "perl", "-e", #"print "x" x 400000; sleep 1000"#],
            launcher: ["/bin/sh", "-c", script], env: fixture.env
        )
        #expect(await eventually { fixture.read("status") == "124" }, "status: \(fixture.read("status"))")
        // The consumer stalls for 60 s (the time limit): a kill blocked on it would end well past this.
        #expect(Date().timeIntervalSince(start) < TestTiming.prompt / .seconds(1))
        #expect(fixture.box.tickets().isEmpty)
        #expect(fixture.read("stderr").contains("idle for 2s"))
        job.signal(SIGKILL)
    }

    @Test func daemonizedGrandchildHoldingPipeDoesNotDelayExit() async throws {
        let fixture = try Fixture()
        let start = Date()
        let job = try fixture.launchPiped(["run", "--max-idle", "60s", "--", "sh", "-c", "sleep 60 & echo hi"], status: "status")
        #expect(await job.wait() == 0)
        // The grandchild holds the pipe for 60 s (the time limit): waiting for it would end well past this.
        #expect(Date().timeIntervalSince(start) < TestTiming.prompt / .seconds(1))
        #expect(fixture.read("status") == "0")
        #expect(job.stdout == "hi\n")
    }

    @Test func childExitingDuringDiagnosticsKeepsItsOwnStatus() async throws {
        let fixture = try Fixture()
        let slow = fixture.file("slow-sample")
        try "#!/bin/sh\nsleep 5\necho SLOW > \"$4\"\n".write(toFile: slow, atomically: true, encoding: .utf8)
        #expect(chmod(slow, 0o755) == 0)
        let (status, job) = try await fixture.box.run(
            ["run", "--max-run", "1s", "--max-idle", "0", "--", "sh", "-c", "sleep 3.5; exit 7"],
            env: fixture.env.merging(["XCSLOT_SAMPLE": slow]) { $1 }
        )
        #expect(status == 7, "stderr: \(job.stderr)")
        #expect(!job.stderr.contains("killed"), "stderr: \(job.stderr)")
        #expect(fixture.box.tickets().isEmpty)
    }

    @Test func statusShowsIdleOnlyForIdleWatchdogRuns() async throws {
        let fixture = try Fixture(budget: 2)
        let box = fixture.box
        let capOnly = try box.launch(["run", "--label", "cap-job", "--max-run", "60m", "--max-idle", "0", "--"] + box.blocker("h"), env: fixture.env)
        let watched = try box.launch(["run", "--label", "idle-job", "--max-idle", "60m", "--"] + box.blocker("i"), env: fixture.env)
        #expect(await eventually { box.orderLines().count == 2 })
        let (_, status) = try await box.run(["status"])
        let lines = status.stdout.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.contains("cap-job") && !$0.contains("idle") }, "status: \(status.stdout)")
        #expect(lines.contains { $0.contains("idle-job") && $0.contains("idle <1m") }, "status: \(status.stdout)")
        box.go("all")
        #expect(await capOnly.wait() == 0)
        #expect(await watched.wait() == 0)
    }

    @Test func staleSampleTempsAreSweptWhenCaptureStarts() async throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.hangsDir, withIntermediateDirectories: true)
        let old = fixture.hangsDir.appending(path: ".tmp-sample-1-old"), fresh = fixture.hangsDir.appending(path: ".tmp-sample-2-new")
        for url in [old, fresh] { FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8)) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: old.path)
        let (status, _) = try await fixture.box.run(["run", "--max-run", "1s", "--max-idle", "0", "--", "sleep", "1000"], env: fixture.env)
        #expect(status == 124)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func stalledStderrConsumerDoesNotBlockKillOrExit() async throws {
        let fixture = try Fixture()
        let pids = fixture.file("pids"), statusFile = fixture.file("status")
        let script = #"for i in 1 2 3 4 5 6 7 8 9 10; do sleep 1000 & echo $! >> '\#(pids)'; done; perl -e 'print "x" x 400000'; wait"#
        let launcher = #"{ "$0" "$@"; echo $? > '\#(statusFile)'; } 2>&1 | sleep 40"#
        let start = Date()
        let job = try fixture.box.launch(
            ["run", "--max-idle", "2s", "--", "sh", "-c", script], launcher: ["/bin/sh", "-c", launcher], env: fixture.env
        )
        #expect(await eventually { fixture.read("status") == "124" }, "status: \(fixture.read("status"))")
        #expect(Date().timeIntervalSince(start) < 20)
        let children = fixture.read("pids").split(separator: "\n").compactMap { Int32($0) }
        #expect(children.count == 10)
        #expect(await eventually { children.allSatisfy { !Self.isAlive($0) } }, "tree killed")
        #expect(fixture.box.tickets().isEmpty)
        job.signal(SIGKILL)
    }

    @Test func capOnlyHolderHeartbeatsCtimeNotActivity() async throws {
        let fixture = try Fixture()
        let box = fixture.box
        let holder = try box.launch(
            ["run", "--max-run", "60m", "--max-idle", "0", "--"] + box.blocker("h"),
            env: fixture.env.merging(["XCSLOT_HEARTBEAT_INTERVAL": "0.3"]) { $1 }
        )
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let file = box.ticketsDir().appending(path: try #require(box.tickets().first)).path
        var first = stat()
        #expect(stat(file, &first) == 0)
        #expect(await eventually {
            var now = stat()
            return stat(file, &now) == 0 && now.st_ctimespec.tv_sec >= first.st_ctimespec.tv_sec + 1
        }, "ctime advances")
        var later = stat()
        #expect(stat(file, &later) == 0)
        #expect(later.st_mtimespec.tv_sec == first.st_mtimespec.tv_sec && later.st_mtimespec.tv_nsec == first.st_mtimespec.tv_nsec)
        box.go("all")
        #expect(await holder.wait() == 0)
    }

    @Test func oldHangReportsArePrunedWhenCaptureStarts() async throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.hangsDir, withIntermediateDirectories: true)
        let old = fixture.hangsDir.appending(path: "xcode-1-2-old.txt"), recent = fixture.hangsDir.appending(path: "xcode-1-2-recent.txt")
        for url in [old, recent] { FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8)) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-15 * 86400)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-13 * 86400)], ofItemAtPath: recent.path)
        let (status, _) = try await fixture.box.run(["run", "--max-run", "1s", "--max-idle", "0", "--", "sleep", "1000"], env: fixture.env)
        #expect(status == 124)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }

    // MARK: - Terminal

    @Test func killOnTerminalHandsTerminalBack() async throws {
        let fixture = try Fixture()
        let status = fixture.file("tty-status"), groups = fixture.file("groups")
        let (job, input) = try fixture.box.launchScriptOnTerminal(
            #""$0" run --max-run 1s --max-idle 0 -- sleep 1000; echo $? > '\#(status)'; ps -o tpgid= -o pgid= -p $$ > '\#(groups)'"#,
            env: fixture.env
        )
        #expect(await job.wait() != nil)
        #expect(fixture.read("tty-status") == "124")
        let ids = fixture.read("groups").split(whereSeparator: \.isWhitespace).map(String.init)
        #expect(ids.count == 2 && ids.first == ids.last, "the caller's group owns the terminal again: \(ids)")
        #expect(job.stdout.contains("exceeded max run 1s, killed"))
        #expect(fixture.box.tickets().isEmpty)
        try? input.close()
    }

    // MARK: - Overdue reaping

    @Test func stuckHolderIsReapedByNextRun() async throws {
        let fixture = try Fixture()
        let box = fixture.box
        let holder = try box.launch(["run", "--max-run", "5s", "--max-idle", "0", "--"] + box.blocker("h"), env: fixture.env)
        #expect(await eventually { box.orderLines() == ["h-start"] })
        holder.signal(SIGSTOP)  // its watchdog can't fire: the holder's xcslot is stuck
        let waiter = try box.launch(["run", "--"] + box.marker("w"), env: fixture.env.merging(["XCSLOT_REAP_GRACE": "1"]) { $1 })
        #expect(await waiter.wait() == 0)
        #expect(box.orderLines() == ["h-start", "w"])
        // The reaper sent SIGTERM + SIGCONT: the holder resumes and goes down (relay 143 or its own watchdog 124).
        let holderStatus = await holder.wait()
        #expect(holderStatus == 143 || holderStatus == 124, "holder: \(String(describing: holderStatus))")
        #expect(box.tickets().isEmpty)
    }

    @Test func overdueHolderKeptWithoutReapGraceOverride() async throws {
        let fixture = try Fixture()
        let box = fixture.box
        let holder = try box.launch(["run", "--max-run", "5s", "--max-idle", "0", "--"] + box.blocker("h"), env: fixture.env)
        #expect(await eventually { box.orderLines() == ["h-start"] })
        holder.signal(SIGSTOP)
        defer { holder.signal(SIGCONT) }
        // Default grace (120 s): 3 s past the cap is not overdue.
        let (status, job) = try await box.run(["run", "--max-wait", "3", "--", "true"], env: fixture.env)
        #expect(status == 75, "stderr: \(job.stderr)")
        #expect(holder.isRunning)
    }

    // MARK: - Ticket maxRun, enqueue sweep

    @Test func ticketStoresMaxRunFromOptions() async throws {
        let fixture = try Fixture(budget: 4)
        let box = fixture.box
        let jobs = try [
            box.launch(["run", "--label", "ninety", "--max-run", "90s", "--"] + box.blocker("a")),
            box.launch(["run", "--label", "off", "--max-run", "0", "--"] + box.blocker("b")),
            box.launch(["run", "--label", "default", "--"] + box.blocker("c")),
            box.launch(["run", "--label", "noidle", "--max-idle", "0", "--"] + box.blocker("d")),
        ]
        #expect(await eventually { box.orderLines().count == 4 })
        var byLabel: [String: [String: Any]] = [:]
        for name in box.tickets() {
            let data = try Data(contentsOf: box.ticketsDir().appending(path: name))
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            byLabel[object["label"] as? String ?? ""] = object
        }
        #expect(byLabel["ninety"]?["maxRun"] as? Int == 90)
        #expect(byLabel["off"].map { $0["maxRun"] == nil } == true)
        #expect(byLabel["default"]?["maxRun"] as? Int == 3600)
        #expect(byLabel["default"]?["maxIdle"] as? Int == 600)
        #expect(byLabel["off"]?["maxIdle"] as? Int == 600)
        #expect(byLabel["noidle"].map { $0["maxIdle"] == nil } == true)
        box.go("all")
        for job in jobs { #expect(await job.wait() == 0) }
    }

    @Test func enqueueSweepFailureFailsOpen() async throws {
        let fixture = try Fixture()
        let tickets = fixture.box.ticketsDir()
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        #expect(chmod(tickets.path, 0o300) == 0)  // writable, not listable: the sweep's opendir fails
        defer { chmod(tickets.path, 0o755) }
        let (status, job) = try await fixture.box.run(["run", "--", "sh", "-c", "echo \"[$XCSLOT_TICKET]\"; exit 3"])
        #expect(status == 3)
        #expect(job.stdout == "[]\n")
        #expect(job.stderr.hasPrefix("xcslot: queue unavailable (opendir "))
    }
}
