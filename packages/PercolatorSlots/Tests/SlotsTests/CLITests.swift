import Darwin
import Foundation
import Slots
import Testing

/// End-to-end `xcslot` (built by `swift test`: the test target depends on it; located by `XcslotBinary`). Each test has its own
/// `XCSLOT_HOME`.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CLITests {
    // MARK: - Pass-through

    @Test func childExitStatusAndOutputPassThrough() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(["run", "--", "sh", "-c", "echo hi; echo oops >&2; exit 7"])
        #expect(status == 7)
        #expect(job.stdout == "hi\n")
        #expect(job.stderr.contains("oops"))
        #expect(box.tickets().isEmpty)
    }

    @Test func childSignalBecomes128PlusN() async throws {
        let box = try CLISandbox()
        #expect(try await box.run(["run", "--", "sh", "-c", "kill -TERM $$"]).status == 143)
    }

    @Test func missingCommandIs127() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(["run", "--", "/nonexistent/xcslot-test-tool"])
        #expect(status == 127)
        #expect(job.stderr.contains("/nonexistent/xcslot-test-tool"))
        #expect(box.tickets().isEmpty)
    }

    @Test func usageErrorsExit64() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(["run", "true"])
        #expect(status == 64)
        #expect(job.stderr.contains("usage: xcslot"))
        #expect(try await box.run(["frobnicate"]).status == 64)
        let version = try await box.run(["--version"])
        #expect(version.status == 0)
        #expect(version.job.stdout.hasPrefix("xcslot "))
    }

    @Test func childEnvironment() async throws {
        let box = try CLISandbox(budget: 2)
        let (status, job) = try await box.run(
            ["run", "--weight", "2", "--", "sh", "-c", #"echo "$XCSLOT_TICKET|$XCSLOT_POOL|$XCSLOT_HELD|$XCSLOT_JOBS""#],
            env: ["XCSLOT_HELD": "vm"]
        )
        #expect(status == 0)
        let parts = job.stdout.trimmingCharacters(in: .newlines).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        #expect(parts.count == 4)
        #expect(parts.first == "xcode:1")
        #expect(parts.dropFirst().first == "xcode")
        #expect(parts.dropFirst(2).first == "vm:xcode")
        #expect(parts.last == "\(ProcessInfo.processInfo.activeProcessorCount)", "alone: the whole machine")
    }

    // MARK: - Queueing

    @Test func budgetOneSerializes() async throws {
        let box = try CLISandbox(budget: 1)
        let script = "echo start >> '\(box.order.path)'; sleep 0.5; echo end >> '\(box.order.path)'"
        let first = try box.launch(["run", "--", "sh", "-c", script])
        let second = try box.launch(["run", "--", "sh", "-c", script])
        #expect(await first.wait() == 0)
        #expect(await second.wait() == 0)
        #expect(box.orderLines() == ["start", "end", "start", "end"])
    }

    @Test func budgetTwoOverlaps() async throws {
        let box = try CLISandbox(budget: 2)
        let script = "echo start >> '\(box.order.path)'; sleep 1; echo end >> '\(box.order.path)'"
        let first = try box.launch(["run", "--", "sh", "-c", script])
        let second = try box.launch(["run", "--", "sh", "-c", script])
        #expect(await first.wait() == 0)
        #expect(await second.wait() == 0)
        #expect(box.orderLines() == ["start", "start", "end", "end"])
    }

    @Test func weightOneBackfillsPastABlockedWeightTwoHead() async throws {
        let box = try CLISandbox(budget: 2)
        let a = try box.launch(["run", "--"] + box.blocker("a"))
        #expect(await eventually { box.orderLines() == ["a-start"] })
        let b = try box.launch(["run", "--weight", "2", "--"] + box.marker("b"))
        #expect(await eventually { box.tickets().count == 2 })
        let c = try box.launch(["run", "--"] + box.marker("c"))
        #expect(await c.wait() == 0, "c fits the free slot and backfills past the young weight-2 head")
        #expect(box.orderLines() == ["a-start", "c"])
        box.go("a")
        #expect(await a.wait() == 0)
        #expect(await b.wait() == 0)
        #expect(box.orderLines() == ["a-start", "c", "a-end", "b"])
    }

    // MARK: - Budget changes while waiting (#592)

    /// `sh -c` that appends `<name>-<XCSLOT_JOBS>` to the order file.
    private func jobsMarker(_ box: CLISandbox, _ name: String) -> [String] {
        ["sh", "-c", "echo \(name)-$XCSLOT_JOBS >> '\(box.order.path)'"]
    }

    @Test func raisedBudgetAdmitsWaiterWhileHoldersRun() async throws {
        let box = try CLISandbox(budget: nil)
        try box.store.setBudget(pool: "xcode", budget: 2)
        let a = try box.launch(["run", "--"] + box.blocker("a"))
        let b = try box.launch(["run", "--"] + box.blocker("b"))
        #expect(await eventually { box.orderLines().count == 2 })
        let c = try box.launch(["run", "--"] + jobsMarker(box, "c"))
        #expect(await eventually { box.tickets().count == 3 })
        try box.store.setBudget(pool: "xcode", budget: 3)
        let expectedJobs = JobsHint.jobs(cores: ProcessInfo.processInfo.activeProcessorCount, weight: 1, used: 2)
        #expect(await eventually { box.orderLines().contains("c-\(expectedJobs)") }, "admitted with both holders still running")
        #expect(await c.wait() == 0)
        #expect(a.isRunning && b.isRunning)
        box.go("all")
        #expect(await a.wait() == 0)
        #expect(await b.wait() == 0)
    }

    @Test func loweredBudgetKeepsHoldersAndGatesNewAdmissions() async throws {
        let box = try CLISandbox(budget: nil)
        try box.store.setBudget(pool: "xcode", budget: 2)
        let a = try box.launch(["run", "--"] + box.blocker("a"))
        let b = try box.launch(["run", "--"] + box.blocker("b"))
        #expect(await eventually { box.orderLines().count == 2 })
        try box.store.setBudget(pool: "xcode", budget: 1)
        let c = try box.launch(["run", "--"] + box.marker("c"))
        #expect(await eventually { box.tickets().count == 3 })
        box.go("a")
        #expect(await a.wait() == 0)
        try await Task.sleep(for: .seconds(1))
        #expect(!box.orderLines().contains("c"), "one holder left fills the lowered budget")
        #expect(b.isRunning, "lowering never evicts a holder")
        box.go("b")
        #expect(await b.wait() == 0)
        #expect(await c.wait() == 0)
        #expect(box.orderLines().last == "c")
    }

    @Test func environmentBudgetWinsOverRaisedConfig() async throws {
        let box = try CLISandbox(budget: 2)
        let a = try box.launch(["run", "--"] + box.blocker("a"))
        let b = try box.launch(["run", "--"] + box.blocker("b"))
        #expect(await eventually { box.orderLines().count == 2 })
        let c = try box.launch(["run", "--"] + box.marker("c"))
        #expect(await eventually { box.tickets().count == 3 })
        try box.store.setBudget(pool: "xcode", budget: 3)
        try await Task.sleep(for: .seconds(1))
        #expect(!box.orderLines().contains("c"), "XCSLOT_BUDGET=2 still decides")
        box.go("all")
        #expect(await a.wait() == 0)
        #expect(await b.wait() == 0)
        #expect(await c.wait() == 0)
    }

    @Test func noWaitGivesUpImmediately() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--label", "holder-job", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(["run", "--no-wait", "--", "true"])
        #expect(status == 75)
        #expect(job.stderr.contains("holder-job"))
        #expect(job.stderr.contains("xcslot: gave up after 0s waiting for xcode"))
        #expect(box.tickets().count == 1)
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test func maxWaitGivesUpAfterLimit() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let start = Date()
        let (status, job) = try await box.run(["run", "--max-wait", "1", "--", "true"])
        let elapsed = Date().timeIntervalSince(start)
        #expect(status == 75)
        // The holder never finishes on its own: past the 1 s limit the only alternative is waiting forever.
        #expect(elapsed >= 0.9 && elapsed < TestTiming.prompt / .seconds(1), "gave up after \(elapsed) s")
        #expect(job.stderr.contains("xcslot: gave up after 1s waiting for xcode"))
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test(arguments: [SIGTERM, SIGINT, SIGHUP, SIGQUIT])
    func signalWhileWaitingRemovesTicket(_ sig: Int32) async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--"] + box.marker("w"))
        #expect(await eventually { box.tickets().count == 2 && waiter.stderr.contains("waiting for xcode") })
        waiter.signal(sig)
        #expect(await waiter.wait() == 128 + sig)
        #expect(box.tickets().count == 1)
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(!box.orderLines().contains("w"))
    }

    @Test(arguments: [(SIGTERM, "TERM"), (SIGINT, "INT"), (SIGHUP, "HUP"), (SIGQUIT, "QUIT")])
    func signalWhileRunningIsForwardedToTheGroup(_ sig: Int32, _ name: String) async throws {
        let box = try CLISandbox()
        let order = box.order.path
        let script = "trap 'echo trapped >> \(order); exit \(128 + sig)' \(name); echo ready >> \(order); "
            + "while [ ! -e '\(box.dir.path)/go-all' ]; do sleep 0.05; done"
        let job = try box.launch(["run", "--", "sh", "-c", script])
        #expect(await eventually { box.orderLines() == ["ready"] })
        job.signal(sig)
        #expect(await job.wait() == 128 + sig)
        #expect(box.orderLines() == ["ready", "trapped"])
        #expect(box.tickets().isEmpty)
    }

    @Test func killedHolderIsReclaimed() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--"] + box.marker("w"))
        #expect(await eventually { box.tickets().count == 2 })
        holder.signal(SIGKILL)
        let killed = Date()
        #expect(await waiter.wait() == 0)
        // Unreclaimed, the waiter would wait for the orphaned blocker forever.
        #expect(Date().timeIntervalSince(killed) < TestTiming.prompt / .seconds(1))
        #expect(box.orderLines() == ["h-start", "w"], "the orphaned blocker keeps running unqueued")
        box.go("h")
    }

    // MARK: - Nesting, disable, fail-open

    @Test func nestedSamePoolPassesThrough() async throws {
        let box = try CLISandbox(budget: 1)
        let (status, job) = try await box.run(["run", "--", box.binary, "run", "--", "sh", "-c", "echo inner"])
        #expect(status == 0)
        #expect(job.stdout == "inner\n")
    }

    @Test func nestedLowerRankedPoolIsRefused() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(["run", "--", box.binary, "run", "--pool", "vm", "--", "true"])
        #expect(status == 64)
        #expect(job.stderr.contains("cannot acquire pool vm while holding xcode"))
        #expect(box.tickets("vm").isEmpty)
    }

    @Test func disableRunsDirectlyWithoutTicket() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(
            ["run", "--", "sh", "-c", "ls '\(box.ticketsDir().path)' 2>/dev/null; echo \"[$XCSLOT_TICKET]\"; exit 4"],
            env: ["XCSLOT_DISABLE": "1"]
        )
        #expect(status == 4)
        #expect(job.stdout == "[]\n")
        #expect(job.stderr.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.home.appending(path: "v1").path))
    }

    @Test func failsOpenWhenStoreUnusable() async throws {
        let box = try CLISandbox()
        FileManager.default.createFile(atPath: box.home.path, contents: Data("not a dir".utf8))
        let (status, job) = try await box.run(["run", "--", "sh", "-c", "echo ran; exit 3"])
        #expect(status == 3)
        #expect(job.stdout == "ran\n")
        #expect(job.stderr.hasPrefix("xcslot: queue unavailable ("))
        #expect(job.stderr.contains("), running unqueued"))
    }

    @Test func storeFailureWhileWaitingFailsOpen() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--", "sh", "-c", "echo unqueued >> '\(box.order.path)'; echo \"[$XCSLOT_TICKET]\"; exit 5"])
        #expect(await eventually { box.tickets().count == 2 && waiter.stderr.contains("waiting for xcode") })
        let tickets = box.ticketsDir().path
        #expect(chmod(tickets, 0) == 0)
        defer { chmod(tickets, 0o755) }
        #expect(await waiter.wait() == 5)  // the 2 s tick re-checks, the scan throws
        #expect(chmod(tickets, 0o755) == 0)
        #expect(waiter.stderr.contains("xcslot: queue unavailable (opendir "))
        #expect(waiter.stderr.contains("), running unqueued"))
        #expect(waiter.stdout == "[]\n")
        #expect(box.orderLines() == ["h-start", "unqueued"])
        // Its ticket could not be unlinked while the dir was unreadable, but its lock died with the exec: no longer live.
        let status = try await box.run(["status", "--json"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pool = try #require(try decoder.decode(StoreSnapshot.self, from: Data(status.job.stdout.utf8)).pools.first)
        #expect(pool.waiting.isEmpty)
        #expect(pool.running.count == 1)
        // `status` is read-only: the dead waiter's file waits for a mutating sweep (#1008).
        #expect(box.tickets().count == 2)
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test func nonExecutableIs126() async throws {
        let box = try CLISandbox()
        let file = box.dir.appending(path: "not-executable.sh")
        try "#!/bin/sh\necho hi\n".write(to: file, atomically: true, encoding: .utf8)
        let (status, job) = try await box.run(["run", "--", file.path])
        #expect(status == 126)
        #expect(job.stderr.contains("Permission denied"))
        #expect(box.tickets().isEmpty)
    }

    @Test func stoppedChildStillTerminatesOnForwardedSignal() async throws {
        let box = try CLISandbox()
        let job = try box.launch(["run", "--", "sh", "-c", "echo stopping >> '\(box.order.path)'; kill -STOP $$; echo resumed >> '\(box.order.path)'"])
        #expect(await eventually { box.orderLines() == ["stopping"] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(job.isRunning, "a stopped child without a terminal is waited on, not abandoned")
        job.signal(SIGTERM)
        #expect(await job.wait() == 143)
        #expect(box.tickets().isEmpty)
    }

    @Test(arguments: [false, true])
    func inheritedIgnoredSignalStaysIgnored(_ disabled: Bool) async throws {
        let box = try CLISandbox()
        let probe = "kill -HUP $$; echo survived"
        let (status, job) = try await box.run(
            ["run", "--", "sh", "-c", probe],
            launcher: ["/bin/sh", "-c", #"trap "" HUP; exec "$0" "$@""#],
            env: disabled ? ["XCSLOT_DISABLE": "1"] : [:]
        )
        #expect(status == 0)
        #expect(job.stdout == "survived\n")
        // Control: without the inherited ignore the child dies of SIGHUP.
        #expect(try await box.run(["run", "--", "sh", "-c", probe], env: disabled ? ["XCSLOT_DISABLE": "1"] : [:]).status == 129)
    }

    @Test func invalidMaxWaitEnvironmentWarnsAndUsesDefault() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(["run", "--", "true"], env: ["XCSLOT_MAX_WAIT": "soon"])
        #expect(status == 0)
        #expect(job.stderr == "xcslot: ignoring invalid XCSLOT_MAX_WAIT=soon\n")
    }

    @Test func invalidMaxWaitWarnsOnlyWhenUsed() async throws {
        let box = try CLISandbox()
        let bogus = ["XCSLOT_MAX_WAIT": "soon"]
        #expect(try await box.run(["run", "--max-wait", "5", "--", "true"], env: bogus).job.stderr.isEmpty)
        #expect(try await box.run(["run", "--no-wait", "--", "true"], env: bogus).job.stderr.isEmpty)
        var disabled = bogus
        disabled["XCSLOT_DISABLE"] = "1"
        #expect(try await box.run(["run", "--", "true"], env: disabled).job.stderr.isEmpty)
        // Outer (queued) warns once; the nested same-pool passthrough does not.
        let nested = try await box.run(["run", "--", box.binary, "run", "--", "true"], env: bogus)
        #expect(nested.status == 0)
        #expect(nested.job.stderr == "xcslot: ignoring invalid XCSLOT_MAX_WAIT=soon\n")
    }

    @Test func closedStdinStillSpawns() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(
            ["run", "--", "sh", "-c", "if [ -e /dev/fd/0 ]; then echo open; else echo closed; fi; exit 6"],
            launcher: ["/bin/sh", "-c", #"exec <&-; exec "$0" "$@""#]
        )
        #expect(status == 6)
        // Still closed in the child: xcslot's own fds (a ticket lock may take slot 0) never leak into it.
        #expect(job.stdout == "closed\n")
        #expect(box.tickets().isEmpty)
    }

    // MARK: - Terminal job control

    @Test func controllingTerminalUsedEvenWithStdinRedirected() async throws {
        let box = try CLISandbox()
        let (job, input, statusFile) = try box.launchOnTerminal(
            ["run", "--", "sh", "-c", "read line < /dev/tty; echo got:$line"], stdinFromNull: true
        )
        input.write(Data("hello\n".utf8))
        #expect(await job.wait() == 0)
        #expect(job.stdout.contains("got:hello"), "stdout: \(job.stdout)")
        #expect(try String(contentsOf: statusFile, encoding: .utf8) == "0\n")
        #expect(box.tickets().isEmpty)
        try? input.close()
    }

    @Test func terminalInputReachesChild() async throws {
        let box = try CLISandbox()
        let (job, input, statusFile) = try box.launchOnTerminal(["run", "--", "sh", "-c", "read line; echo got:$line"])
        input.write(Data("hello\n".utf8))
        #expect(await job.wait() == 0)
        #expect(job.stdout.contains("got:hello"), "stdout: \(job.stdout)")
        #expect(try String(contentsOf: statusFile, encoding: .utf8) == "0\n")
        #expect(box.tickets().isEmpty)
        try? input.close()
    }

    /// A real ^C (0x03 into the pty) reaches only the child's group; xcslot re-raises SIGINT on itself, so bash sees a
    /// signal death and aborts the calling script like it would without xcslot.
    @Test func terminalCtrlCAbortsCallingScriptAndFreesTicket() async throws {
        let box = try CLISandbox()
        let marker = box.dir.appending(path: "status-seen").path
        let (job, input) = try box.launchScriptOnTerminal(
            #""$0" run -- sh -c 'echo ready; exec sleep 30'; echo "status=$?" > '\#(marker)'; echo AFTER"#, shell: "/bin/bash"
        )
        #expect(await eventually { job.stdout.contains("ready") })
        #expect(box.tickets().count == 1)
        input.write(Data([0x03]))  // VINTR: SIGINT to the terminal's foreground group = the child's
        _ = await job.wait()
        #expect(!job.stdout.contains("AFTER"), "stdout: \(job.stdout)")
        #expect(!FileManager.default.fileExists(atPath: marker), "\((try? String(contentsOfFile: marker, encoding: .utf8)) ?? "")")
        #expect(box.tickets().isEmpty)
        try? input.close()
    }

    @Test func initialHandOffOnlyWithTerminalStdin() async throws {
        let box = try CLISandbox()
        let probe = "ps -o tpgid= -o pgid= -p $$"
        let piped = box.dir.appending(path: "piped").path, tty = box.dir.appending(path: "tty").path
        let (job, input) = try box.launchScriptOnTerminal(
            #"echo x | "$0" run -- sh -c '\#(probe)' > '\#(piped)'; "$0" run -- sh -c '\#(probe)' > '\#(tty)'"#
        )
        #expect(await job.wait() != nil)
        func groups(_ path: String) -> [String] {
            ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        }
        let pipedGroups = groups(piped), ttyGroups = groups(tty)
        #expect(pipedGroups.count == 2 && ttyGroups.count == 2, "piped: \(pipedGroups) tty: \(ttyGroups)")
        #expect(pipedGroups.first != pipedGroups.last, "piped stdin: the caller keeps the terminal")
        #expect(ttyGroups.first == ttyGroups.last, "tty stdin: the child's group owns the terminal")
        #expect(box.tickets().isEmpty)
        try? input.close()
    }

    // MARK: - Memory gate (#685)

    @Test func memoryPressureHoldsAFittingRunUntilThePoolEmpties() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--label", "first", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--"] + box.marker("w"), env: ["XCSLOT_MEMORY_PRESSURE": "warn"])
        #expect(await eventually { waiter.stderr.contains("xcslot: waiting for memory (pressure warn, xcode 1/3 used): ") })
        #expect(waiter.stderr.contains(#""first""#))
        #expect(!box.orderLines().contains("w"))
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(await waiter.wait() == 0)
        #expect(box.orderLines() == ["h-start", "h-end", "w"])
    }

    @Test func memoryGatedGiveUpNamesMemory() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(
            ["run", "--max-wait", "1", "--"] + box.marker("w"), env: ["XCSLOT_MEMORY_PRESSURE": "critical"]
        )
        #expect(status == 75)
        #expect(job.stderr.contains("xcslot: gave up after 1s waiting for memory (pressure critical, xcode)"), "stderr: \(job.stderr)")
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    @Test func statusNamesMemoryPressure() async throws {
        let box = try CLISandbox(budget: 3)
        let (status, job) = try await box.run(["status"], env: ["XCSLOT_MEMORY_PRESSURE": "warn"])
        #expect(status == 0)
        #expect(job.stdout.hasPrefix("memory pressure warn: xcode, vm admit only into an empty pool\n"), "stdout: \(job.stdout)")
        let normal = try await box.run(["status"])
        #expect(!normal.job.stdout.contains("memory pressure"))
    }

    @Test func memoryGateOffAdmitsAtOnce() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(
            ["run", "--"] + box.marker("w"), env: ["XCSLOT_MEMORY_PRESSURE": "critical", "XCSLOT_MEMORY_GATE": "0"]
        )
        #expect(status == 0)
        #expect(!job.stderr.contains("waiting for"))
        box.go("h")
        #expect(await holder.wait() == 0)
    }

    // MARK: - Wait lines

    @Test func waitLineOnEntryAndOnChangeOnly() async throws {
        let box = try CLISandbox(budget: 2)
        let a = try box.launch(["run", "--label", "first", "--"] + box.blocker("a"))
        #expect(await eventually { box.orderLines().contains("a-start") })
        let b = try box.launch(["run", "--label", "second", "--"] + box.blocker("b"))
        #expect(await eventually { box.orderLines().contains("b-start") })
        let waiter = try box.launch(["run", "--weight", "2", "--"] + box.marker("w"))
        func waitLines() -> [String] { waiter.stderr.split(separator: "\n").map(String.init).filter { $0.contains("waiting for") } }
        #expect(await eventually { waitLines().count == 1 })
        try await Task.sleep(for: .seconds(3))  // > the 2 s tick: re-checks happen, nothing changed
        #expect(waitLines().count == 1)
        #expect(waitLines().first?.hasPrefix("xcslot: waiting for xcode (2/2 used, 1st in line): ") == true)
        #expect(waitLines().first?.contains(#""first" <1m [1]"#) == true)
        box.go("a")
        #expect(await eventually { waitLines().count == 2 })
        #expect(waitLines().last?.hasPrefix("xcslot: waiting for xcode (1/2 used, 1st in line): ") == true)
        #expect(waitLines().last?.contains("second") == true)
        box.go("b")
        #expect(await waiter.wait() == 0)
        #expect(waiter.stderr.contains("xcslot: running after "))
        #expect(await a.wait() == 0)
        #expect(await b.wait() == 0)
    }

    @Test func noRunningLineWithoutWait() async throws {
        let box = try CLISandbox()
        let (status, job) = try await box.run(["run", "--", "true"])
        #expect(status == 0)
        #expect(job.stderr.isEmpty)
    }

    // MARK: - status, prioritize

    @Test func statusShowsRunningAndWaiting() async throws {
        let box = try CLISandbox(budget: 1)
        let holder = try box.launch(["run", "--label", "holder-job", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--label", "waiter-job", "--"] + box.marker("w"))
        #expect(await eventually { box.tickets().count == 2 })

        let json = try await box.run(["status", "--json"])
        #expect(json.status == 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(StoreSnapshot.self, from: Data(json.job.stdout.utf8))
        let pool = try #require(snapshot.pools.first { $0.name == "xcode" })
        #expect(pool.budget == 1)
        #expect(pool.running.map(\.label) == ["holder-job"])
        #expect(pool.waiting.map(\.label) == ["waiter-job"])

        let human = try await box.run(["status"])
        #expect(human.status == 0)
        let lines = human.job.stdout.split(separator: "\n").map(String.init)
        #expect(lines.first == "xcode 1/1")
        #expect(lines.contains { $0.contains("running") && $0.contains("holder-job") && $0.contains("<1m") })
        #expect(lines.contains { $0.contains("waiting") && $0.contains("waiter-job") })

        let other = try await box.run(["status", "--pool", "vm"])
        #expect(other.job.stdout.split(separator: "\n").first == "vm 0/2")

        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(await waiter.wait() == 0)
    }

    /// #696: the JSON carries a gated pool's non-normal level, the listed-when-missing pool too.
    @Test func statusJSONCarriesTheMemoryLevel() async throws {
        let box = try CLISandbox(budget: 1)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let warn = try await box.run(["status", "--json"], env: ["XCSLOT_MEMORY_PRESSURE": "warn"])
        #expect(warn.status == 0)
        let pools = try decoder.decode(StoreSnapshot.self, from: Data(warn.job.stdout.utf8)).pools
        #expect(pools.map(\.name) == ["xcode"] && pools.first?.memory == .warn)
        let normal = try await box.run(["status", "--json"])
        #expect(try decoder.decode(StoreSnapshot.self, from: Data(normal.job.stdout.utf8)).pools.first?.memory == nil)
        #expect(!normal.job.stdout.contains("\"memory\""))
    }

    @Test func statusShowsIdleForRunningAndJSONHasLastActivityAt() async throws {
        let box = try CLISandbox(budget: 1)
        let holder = try box.launch(["run", "--label", "holder-job", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--label", "waiter-job", "--"] + box.marker("w"))
        #expect(await eventually { box.tickets().count == 2 })

        let human = try await box.run(["status"])
        let lines = human.job.stdout.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.contains("running") && $0.contains("holder-job") && $0.contains("idle <1m") })
        #expect(!lines.contains { $0.contains("waiting") && $0.contains("idle") })

        let json = try await box.run(["status", "--json"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(StoreSnapshot.self, from: Data(json.job.stdout.utf8))
        let pool = try #require(snapshot.pools.first { $0.name == "xcode" })
        #expect(pool.running.first?.lastActivityAt != nil)
        #expect(pool.waiting.first?.lastActivityAt == nil)
        #expect(json.job.stdout.contains("\"lastActivityAt\""))

        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(await waiter.wait() == 0)
    }

    @Test func prioritizedWorktreeAdmittedFirst() async throws {
        let box = try CLISandbox(budget: 1)
        let plain = try box.makeDir("plain"), urgent = try box.makeDir("urgent")
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let first = try box.launch(["run", "--"] + box.marker("plain"), cwd: plain)
        #expect(await eventually { box.tickets().count == 2 })
        let second = try box.launch(["run", "--"] + box.marker("urgent"), cwd: urgent)
        #expect(await eventually { box.tickets().count == 3 })
        let prioritize = try await box.run(["prioritize", urgent.path, "--for", "10m"])
        #expect(prioritize.status == 0)
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(await first.wait() == 0)
        #expect(await second.wait() == 0)
        #expect(box.orderLines() == ["h-start", "h-end", "urgent", "plain"])

        #expect(try await box.run(["prioritize", "--clear"]).status == 0)
        #expect(!FileManager.default.fileExists(atPath: box.home.appending(path: "v1/pools/xcode/priority").path))
    }

    // MARK: - sim

    @Test func simRegisterListPrune() async throws {
        let box = try CLISandbox()
        let kept = try box.makeDir("kept"), gone = try box.makeDir("gone"), cwd = try box.makeDir("cwd")
        let log = box.dir.appending(path: "xcrun.log").path
        let xcrun = box.dir.appending(path: "fake-xcrun")
        try """
        #!/bin/sh
        echo "$@" >> '\(log)'
        case "$3" in
          U-INVALID) echo "Invalid device: $3" >&2; exit 1 ;;
          U-BROKEN) echo "simctl exploded" >&2; exit 2 ;;
        esac
        exit 0
        """.write(to: xcrun, atomically: true, encoding: .utf8)
        #expect(chmod(xcrun.path, 0o755) == 0)

        for (udid, worktree) in [("U-KEPT", kept), ("U-GONE", gone), ("U-INVALID", gone), ("U-BROKEN", gone)] {
            #expect(try await box.run(["sim", "register", udid, "--worktree", worktree.path]).status == 0)
        }
        // A worktree on a volume that isn't mounted may come back with the disk: never pruned.
        let unmounted = "/Volumes/xcslot-unmounted-\(UUID().uuidString)/wt"
        #expect(!FileManager.default.fileExists(atPath: (unmounted as NSString).deletingLastPathComponent))
        #expect(try await box.run(["sim", "register", "U-UNMOUNTED", "--worktree", unmounted]).status == 0)
        #expect(try await box.run(["sim", "register", "U-CWD"], cwd: cwd).status == 0)

        let list = try await box.run(["sim", "list", "--json"])
        #expect(list.status == 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = try decoder.decode([SimRegistry.Entry].self, from: Data(list.job.stdout.utf8))
        #expect(Set(entries.map(\.udid)) == ["U-KEPT", "U-GONE", "U-INVALID", "U-BROKEN", "U-CWD", "U-UNMOUNTED"])
        #expect(entries.first { $0.udid == "U-CWD" }?.worktree == cwd.path)
        #expect(try await box.run(["sim", "list"]).job.stdout.contains("U-KEPT"))

        try FileManager.default.removeItem(at: gone)
        let prune = try await box.run(["sim", "prune"], env: ["XCSLOT_XCRUN": xcrun.path])
        #expect(prune.status == 1, "U-BROKEN could not be deleted")
        #expect(prune.job.stderr.contains("U-BROKEN"))
        let calls = Set(((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        #expect(calls == ["simctl delete U-GONE", "simctl delete U-INVALID", "simctl delete U-BROKEN"])
        let remaining = try decoder.decode([SimRegistry.Entry].self, from: Data(try await box.run(["sim", "list", "--json"]).job.stdout.utf8))
        #expect(Set(remaining.map(\.udid)) == ["U-KEPT", "U-CWD", "U-BROKEN", "U-UNMOUNTED"])
    }
}
