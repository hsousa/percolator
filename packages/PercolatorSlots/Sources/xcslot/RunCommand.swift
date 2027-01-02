import Darwin
import Foundation
import Slots
import SlotsClient

/// `xcslot run` (spec §1 CLI): queue, wait (change-driven wait lines), spawn the child in its own process group with
/// `XCSLOT_*` env, relay signals, release, exit with the child's status. Unqueued paths `exec` the command.
struct RunCommand {
    var options: RunOptions
    let environment: [String: String]
    let dispositions: SignalDispositions
    /// Shim mode (`xcslot shim <tool>`): a lock-order refusal prints a note and runs the tool unqueued instead of
    /// exiting 64 (a shim never stops the real tool).
    var unqueuedOnRefusal: ShimTool?
    /// Private simulators this run uses unchecked: with any, it is supervised (never `exec`ed) and a failure checks them.
    private var unchecked: [SimCommand.Ensured] = []
    /// Private simulators slimmed while shut down: with any, it is supervised and they are checked after it.
    private var slimmed: [SimAPI.PreparedServices] = []
    /// Slimmed private simulators a parallel test run may clone: with any, it is supervised and their clones watched.
    private var clones: [SimClones.Source] = []

    func execute() async -> Int32 {
        // XCSLOT_BUILD_DIR names this ticket's build folder only (#751): read (`cold`), then gone for every child, exec'd
        // ones included, so a nested ticket detects from its own command.
        unsetenv(BuildState.folderVariable)
        // Ours only (#1602): a nested run's report would replace this one's.
        unsetenv(RunReport.variable)
        unsetenv(TestReport.variable)
        unsetenv(TestRerun.linkVariable)
        if environment["XCSLOT_DISABLE"] == "1" { return ChildProcess.exec(options.command, mask: dispositions.inheritedMask) }
        let nesting = Nesting.decide(pool: options.pool, environment: environment)
        if case .refuse(let message) = nesting, unqueuedOnRefusal == nil {
            Console.error(message)
            return ExitCode.usage
        }
        if case .refuse(let message) = nesting, let tool = unqueuedOnRefusal {
            Console.error("\(message); running \(tool.rawValue) unqueued")
        }
        // Before the device lease and the cold probe, so both see the rewritten destinations (#1016). The label stays the
        // caller's command's: history is keyed by it.
        var run = self
        run.options.label = label
        let rewrite = SimIsolation.rewrite(options.command, environment: environment)
        run.options.command = rewrite.command
        run.unchecked = rewrite.unchecked
        run.slimmed = rewrite.slimmed
        run.clones = rewrite.clones
        // From before the child starts to after it exits (#1361): a clone boots ~0.4 s after it appears.
        let watch = SimIsolation.cloneWatch(rewrite.clones, environment: environment)
        watch?.start()
        defer { watch?.stop() }
        return await run.queueAndRun(nesting)
    }

    private func queueAndRun(_ nesting: NestingDecision) async -> Int32 {
        let udids = DevicePlan.toLease(command: options.command, environment: environment)
        let queued = nesting == .acquire
        // Only where a wait happens, and only when the variable was actually consulted (no --max-wait / --no-wait).
        if queued || !udids.isEmpty, let ignored = options.ignoredMaxWait { Console.error(CLIParse.invalidMaxWaitWarning(ignored)) }
        if queued, let ignored = options.ignoredMaxRun { Console.error(CLIParse.invalidMaxRunWarning(ignored)) }
        if queued, let ignored = options.ignoredMaxIdle { Console.error(CLIParse.invalidMaxIdleWarning(ignored)) }
        if udids.isEmpty, !queued, unchecked.isEmpty, slimmed.isEmpty, clones.isEmpty { return ChildProcess.exec(unqueuedCommand, mask: dispositions.inheritedMask) }

        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        let identity = WorkspaceIdentity.detect(from: Paths.currentDirectory)
        // Device wait and pool wait share the one max wait.
        let start = ContinuousClock.now
        let startedAt = Date()
        let deadline = start + (options.maxWait ?? CLIParse.defaultMaxWait)
        // Before the child starts (it creates the build folder). Once per run, like the weight: a device yield re-enqueues
        // with both.
        let probe = queued ? BuildState.probe(
            command: options.command, environment: environment, cwd: Paths.currentDirectory.path,
            derivedDataRoot: DerivedData.root(environment: environment)
        ) : nil
        // So `derived-data delete --gone` reclaims it once this checkout is deleted (#1221). Fails open.
        DerivedDataCommand.record(probe, identity: identity, environment: environment)
        let cold = probe.map(BuildState.isCold)
        // One run per build folder (#815): admission keeps a second ticket on it waiting.
        let build = BuildRun(cold: cold, folder: BuildState.exclusiveFolder(command: options.command, probe: probe))
        let weight = queued ? resolvedWeight(store: store, identity: identity, cold: cold) : options.weight
        // Across device yields: a folder wait before one still counts for the run's record (#815).
        var folderWaited = false
        var memoryHold = MemoryHoldTimer()
        // The queued hint is printed once per run, across device yields (#1008).
        var hinted = false
        while true {
            let lease: DeviceLease?
            switch await leaseDevices(udids, store: store, identity: identity, deadline: deadline) {
            case .leased(let leased): lease = leased
            case .exit(let code): return code
            }
            guard queued else { return runUnqueued(lease) }
            if let status = await runQueued(
                store: store, identity: identity, weight: weight, build: build, lease: lease, start: start, startedAt: startedAt,
                deadline: deadline, folderWaited: &folderWaited, memoryHold: &memoryHold, hinted: &hinted
            ) { return status }
            // Yielded: a nested run holding a slot waits for our device while we wait for a slot. Start over.
        }
    }

    /// Enqueue, wait, run. nil = yielded the device lease (ticket and lease released; the caller leases again).
    /// `folderWaited`: an earlier ticket of this run waited for its build folder; set when this one does. `memoryHold` adds
    /// up over this run's tickets.
    private func runQueued(
        store: SlotStore, identity: WorkspaceIdentity, weight: Int, build: BuildRun, lease: DeviceLease?, start: ContinuousClock.Instant,
        startedAt: Date, deadline: ContinuousClock.Instant, folderWaited: inout Bool, memoryHold: inout MemoryHoldTimer,
        hinted: inout Bool
    ) async -> Int32? {
        let held: HeldTicket
        do {
            held = try store.enqueue(
                pool: options.pool, weight: weight, identity: identity,
                label: label, command: options.command,
                maxRun: options.maxRun.flatMap { $0 > .zero ? Int($0.components.seconds) : nil },
                maxIdle: options.maxIdle.flatMap { $0 > .zero ? Int($0.components.seconds) : nil }, cold: build.cold,
                buildFolder: build.folder, lendsPriority: options.lendsPriority, grace: reapGrace
            )
        } catch {
            return failOpen(error, lease: lease)
        }
        let relay = SignalRelay(waiting: held, signals: dispositions.active)
        let timeline = TimelineRecorder.start(root: store.root, ticket: held.ticket, startedAt: startedAt, environment: environment)
        if let timeline {
            relay.onWaitingExit { status in timeline.finish([TimelineEvent(at: Date(), kind: .exit, exit: status, seconds: 0)]) }
        }

        let budget: Int
        let folderWait: Bool
        let admission = await waitForAdmission(
            held, store: store, deadline: deadline, lease: lease, timeline: timeline, folderWaited: folderWaited, memoryHold: &memoryHold,
            hinted: &hinted
        )
        if case .yielded(true) = admission { folderWaited = true }
        switch admission {
        case .admitted(let admittedBudget, let waitedForFolder):
            budget = admittedBudget
            folderWait = waitedForFolder
        case .yielded:
            relay.uninstall()
            held.release()
            lease?.release()
            let line = WaitMessage.deviceYielded(udids: lease?.udids ?? [])
            Console.error(line)
            timeline?.finish([TimelineEvent(at: Date(), kind: .yielded, message: line)])
            return nil
        case .gaveUp(let memory, let folder):
            relay.finish()
            held.release()
            lease?.release()
            let line = WaitMessage.gaveUp(
                pool: options.pool, after: options.maxWait ?? CLIParse.defaultMaxWait, memory: memory, folder: folder
            )
            Console.error(line)
            timeline?.finish([
                TimelineEvent(at: Date(), kind: .gaveUp, message: line), TimelineEvent(at: Date(), kind: .exit, exit: ExitCode.gaveUp, seconds: 0),
            ])
            return ExitCode.gaveUp
        case .failed(let error):
            relay.uninstall()
            held.release()
            timeline?.finish([TimelineEvent(at: Date(), kind: .unqueued, message: "queue unavailable (\(error.reason)), running unqueued")])
            return failOpen(error, lease: lease)
        }
        lease?.started()
        let waited = ContinuousClock.now - start
        if waited >= .seconds(1) { Console.error(WaitMessage.running(after: Double(waited.components.seconds))) }

        let ticket = held.ticket
        let jobs = jobs(ticket: ticket, used: held.usedAtAdmission ?? 0, budget: budget, store: store)
        let childEnvironment = childEnvironment(ticket: ticket, jobs: jobs, lease: lease, timeline: timeline)
        let command = JobsFlag.command(options.command, jobs: jobs)
        let qos = RunQoS.decide(environment: environment, prioritized: held.prioritizedAtAdmission)
        if let ignored = qos.ignored { Console.error(RunQoS.invalidWarning(ignored)) }
        // With a controlling terminal: shell-like job control. The initial hand-off (spawned suspended so it gets the
        // terminal before running) only for an interactive run: stdin a tty and we its foreground group. Otherwise the
        // terminal moves only when the child stops on it (see `supervise`). No terminal (agents/CI): a background
        // group reached via the relay.
        let terminal = Terminal.open()
        let suspended = isatty(0) == 1 && terminal?.isForeground == true
        // Run cap / idle watchdog: nil when both limits are 0 (then nothing below changes the plain path). Output is
        // interposed only for the idle watchdog, and only on fd 1/2 that are pipes or sockets; regular files are only
        // statted (activity) and read back (hang report tail).
        let settings = RunWatchdog.Settings(options: options, environment: environment, storeRoot: store.root, relayed: relay.signals)
        let idleOn = (options.maxIdle ?? .zero) > .zero
        let output = OutputMonitor.make(open: dispositions.openStandardFds, interpose: idleOn, timeline: timeline)
        let captured = !output.relays.isEmpty || !output.files.isEmpty
        timeline?.event(TimelineEvent(at: ticket.admittedAt ?? Date(), kind: .admitted, output: captured ? .captured : .notCaptured))
        timeline?.follow(files: output.files)
        let watchdog = RunWatchdog(settings: settings, held: held, output: output, timeline: timeline)
        let meter = RunMeter(interval: WatchdogEnvironment.meterInterval(environment), timeline: timeline)
        let spawned = Date()
        let pid: pid_t
        do {
            pid = try relay.start { () throws(ChildProcess.SpawnError) -> pid_t in
                try ChildProcess.spawn(
                    command, environment: childEnvironment, defaults: relay.signals,
                    mask: dispositions.inheritedMask, inherit: dispositions.openStandardFds, suspended: suspended,
                    redirect: output.redirections, qos: qos.qos
                )
            }
        } catch {
            relay.finish()
            held.release()
            lease?.release()
            Console.error(error.message)
            timeline?.finish([TimelineEvent(at: Date(), kind: .exit, message: error.message, exit: error.exitCode, seconds: 0)])
            return error.exitCode
        }
        output.childStarted()
        watchdog?.start(child: pid)
        meter.start(child: pid)
        let outcome = ChildProcess.supervise(pid, terminal: terminal, suspended: suspended, watchdog: watchdog) {
            meter.stop()
            relay.finish()
        }
        held.release()  // before the (bounded) output flush: a stalled consumer must not keep the slot
        lease?.release()
        output.finish()
        var exit = watchdog?.verdict == nil ? outcome.status : ExitCode.hung
        // A test run that exited 0 without finishing (#1011) or without a match for its filter (#1602): only judged when all
        // its output was captured (the summary may be on either fd).
        let facts = output.capturesAll ? output.summary()?.testFacts : nil
        let bundle = { searching in
            TestBundle.locate(
                command: options.command, environment: environment, printed: facts?.resultBundle, start: spawned, searching: searching
            )
        }
        let unfinished = exit == 0
            ? facts.flatMap { facts in
                TestExitGuard.failure(command: options.command, environment: environment, facts: facts) {
                    relay.uninstall()  // signals work while `xcresulttool` reads the bundle
                    return bundle(true)?.summary()?.totalTestCount
                }
            }
            : nil
        if unfinished != nil { exit = 1 }
        let ran = max(0, Date().timeIntervalSince(ticket.admittedAt ?? Date()))
        timeline?.finish([TimelineEvent(at: Date(), kind: .exit, exit: exit, seconds: ran)])
        // Failed tests only when the output was parsed: nil = unknown, never "none failed".
        let failed = captured ? timeline?.failedTests : nil
        let cost = RunCost(
            budget: budget, used: held.usedAtAdmission, jobs: jobs, qos: qos.qos, meter: meter, failed: failed, folderWait: folderWait,
            memoryHold: memoryHold.hold
        )
        let record = record(ticket: ticket, startedAt: startedAt, cost: cost, exit: exit)
        if !report(record, facts: facts, output: output, bundle: { bundle(false) }) { try? store.history.append(record) }
        if let verdict = watchdog?.verdict {
            BoundedStderr(wall: 3).write(verdict.message)
            checkSimulators(after: exit, relay: relay)
            return ExitCode.hung
        }
        if let sig = outcome.cooperativeSignal { ChildProcess.propagateTerminalSignal(sig) }
        if let unfinished { BoundedStderr(wall: 3).write(unfinished) }
        checkSimulators(after: exit, relay: relay)
        return exit
    }

    /// A failed run, not one ended by a signal (128+n), may mean a reused simulator lost its runtime (#1030). The
    /// finished relay's signals go back to default first: they would be ignored while `simctl` runs.
    /// Slimmed simulators the run booted are checked after any exit (#1321).
    private func checkSimulators(after status: Int32, relay: SignalRelay) {
        let failed = status > 0 && status < 128 && !unchecked.isEmpty
        guard failed || !slimmed.isEmpty else { return }
        relay.uninstall()
        if failed { SimIsolation.checkAfterFailure(unchecked, environment: environment) }
        SimIsolation.checkAfterBoot(slimmed, environment: environment)
    }

    /// The run's `RunHistory` record, appended after the release (never holds the slot). Failures are silent: history never
    /// changes a run's outcome.
    private func record(ticket: Ticket, startedAt: Date, cost: RunCost, exit: Int32) -> RunRecord {
        RunRecord(
            ticket: ticket, startedAt: startedAt, budget: cost.budget, usedAtAdmission: cost.used, jobs: cost.jobs,
            cores: ProcessInfo.processInfo.activeProcessorCount, endedAt: Date(), exit: exit, cpuSeconds: cost.meter.cpuSeconds,
            peakMemoryBytes: cost.meter.peakBytes, qos: cost.qos.rawValue, failed: cost.failed,
            folderWait: cost.folderWait ? true : nil, memoryHold: cost.memoryHold
        )
    }

    /// Writes the `RunReport` the shim asked for; it appends the record then. false = not asked, or not written.
    private func report(_ record: RunRecord, facts: TestOutputFacts?, output: OutputMonitor, bundle: () -> TestBundle?) -> Bool {
        guard let path = environment[RunReport.variable], !path.isEmpty else { return false }
        let restarted = facts.flatMap { $0.restarted ? true : output.filesContain(TestOutputFacts.restartMarker) }
        let report = RunReport(record: record, failedTargets: facts?.failedTargets, restarted: restarted, resultBundle: bundle()?.path)
        guard let data = try? JSONEncoder().encode(report) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }

    /// What a run's history record needs besides its ticket.
    struct RunCost {
        var budget: Int
        var used: Int?
        var jobs: Int
        var qos: RunQoS
        var meter: RunMeter
        var failed: FailedTests?
        var folderWait: Bool
        var memoryHold: MemoryHold?
    }

    /// What `BuildState` read from the command before enqueue (#751, #815).
    struct BuildRun {
        var cold: Bool?
        var folder: String?
    }

    enum WaitOutcome {
        /// With the budget the admitting attempt read; `folderWait`: some attempt found the build folder held (#815).
        case admitted(budget: Int, folderWait: Bool)
        /// Our device lease is wanted by a waiter that holds a slot (`DeviceStore.slotHoldingWaiter`); `folderWait` as for
        /// `admitted`.
        case yielded(folderWait: Bool)
        /// `memory`: the last attempt was held by the memory gate (`.waitingForMemory`); `folder`: by its build folder.
        case gaveUp(memory: MemoryPressure?, folder: String?)
        case failed(any Error)
    }

    enum LeaseOutcome {
        /// nil: nothing to lease (no device, all held by an outer run) or lease I/O failed (fail open).
        case leased(DeviceLease?)
        case exit(Int32)
    }

    /// Leases the devices an `xcodebuild` test run names (`DevicePlan`) before any pool slot is taken, so a job waiting
    /// for a busy simulator never holds a slot.
    private func leaseDevices(
        _ udids: [String], store: SlotStore, identity: WorkspaceIdentity, deadline: ContinuousClock.Instant
    ) async -> LeaseOutcome {
        guard !udids.isEmpty else { return .leased(nil) }
        // Holding any pool (nested run): a top-level holder waiting for a slot yields to us (`slotHoldingWaiter`).
        let holdsSlot = environment["XCSLOT_TICKET"] != nil || !(environment["XCSLOT_HELD"] ?? "").isEmpty
        let claim = DeviceClaim(
            udid: "", pid: getpid(), label: label, project: identity.project, worktree: identity.worktree, since: Date(), holdsSlot: holdsSlot,
            queued: true
        )
        do {
            switch try await store.devices.acquire(udids: udids, claim: claim, deadline: deadline, report: Console.error) {
            case .acquired(let lease): return .leased(lease)
            case .gaveUp(let udid, let holder):
                let limit = options.maxWait ?? CLIParse.defaultMaxWait
                Console.error(WaitMessage.deviceGaveUp(udid: udid, holder: holder, after: limit, now: Date()))
                return .exit(ExitCode.gaveUp)
            }
        } catch {
            Console.error("xcslot: device lease unavailable (\(error.reason)), running without it")
            return .leased(nil)
        }
    }

    /// Runs the command without a ticket (nesting passthrough, lock-order refusal in shim mode, fail-open). Without a
    /// lease or unchecked simulators: `exec`. Else spawn and supervise it (exec would close the lease's CLOEXEC fds),
    /// then release.
    private func runUnqueued(_ lease: DeviceLease?) -> Int32 {
        if lease == nil, unchecked.isEmpty, slimmed.isEmpty, clones.isEmpty { return ChildProcess.exec(unqueuedCommand, mask: dispositions.inheritedMask) }
        var child = environment
        child[BuildState.folderVariable] = nil
        child[RunReport.variable] = nil
        child[TestReport.variable] = nil
        child[TestRerun.linkVariable] = nil
        if let lease {
            lease.started()
            child["XCSLOT_DEVICES"] = DevicePlan.environmentValue(inherited: environment["XCSLOT_DEVICES"], adding: lease.udids)
        }
        let terminal = Terminal.open()
        let suspended = isatty(0) == 1 && terminal?.isForeground == true
        let relay = SignalRelay(waiting: nil, signals: dispositions.active)
        let pid: pid_t
        do {
            pid = try relay.start { () throws(ChildProcess.SpawnError) -> pid_t in
                try ChildProcess.spawn(
                    unqueuedCommand, environment: child, defaults: relay.signals, mask: dispositions.inheritedMask,
                    inherit: dispositions.openStandardFds, suspended: suspended
                )
            }
        } catch {
            relay.finish()
            lease?.release()
            Console.error(error.message)
            return error.exitCode
        }
        let outcome = ChildProcess.supervise(pid, terminal: terminal, suspended: suspended) { relay.finish() }
        lease?.release()
        if let sig = outcome.cooperativeSignal { ChildProcess.propagateTerminalSignal(sig) }
        checkSimulators(after: outcome.status, relay: relay)
        return outcome.status
    }

    /// Without a ticket of its own the command takes the `XCSLOT_JOBS` it inherited (nested passthrough), if any.
    private var unqueuedCommand: [String] { JobsFlag.command(options.command, jobs: JobsFlag.inherited(environment["XCSLOT_JOBS"])) }

    private var label: String { options.label ?? Self.defaultLabel(options.command) }

    /// `--weight N` as given; `auto[:N]`: this pool + project + label + cold's history suggestion, else N.
    private func resolvedWeight(store: SlotStore, identity: WorkspaceIdentity, cold: Bool?) -> Int {
        guard options.autoWeight else { return options.weight }
        let key = WeightSuggestion.Key(pool: options.pool, project: identity.project, label: label, cold: cold ?? false)
        return WeightSuggestion.suggest(
            store.history.records(), for: key, cores: ProcessInfo.processInfo.activeProcessorCount,
            budget: store.budget(pool: options.pool, environment: environment)
        ) ?? options.weight
    }

    /// `tryAdmit` on every store change (vnode watch + 2 s tick) until admitted or `deadline` passes, with the budget
    /// read again each time (a raised `config.json` budget admits waiters at once), memory pressure too (`MemoryGate`;
    /// a memory-pressure dispatch source wakes on level changes). Wait lines only when holders, position, usage or the
    /// memory level change. Holding `lease`: yields when a slot-holding run waits for one of its
    /// devices (checked on each wake; a failed check never yields).
    private func waitForAdmission(
        _ held: HeldTicket, store: SlotStore, deadline: ContinuousClock.Instant, lease: DeviceLease?, timeline: TimelineRecorder?,
        folderWaited: Bool, memoryHold: inout MemoryHoldTimer, hinted: inout Bool
    ) async -> WaitOutcome {
        let devices = store.devices
        let (wake, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watcher = Task.detached {
            for await _ in held.changes { continuation.yield() }
        }
        let timer = Task.detached {
            try? await Task.sleep(until: deadline)
            continuation.yield()
        }
        // Pressure transitions wake the loop at once (the 2 s tick is the backstop); the level itself is re-read.
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global())
        pressure.setEventHandler { continuation.yield() }
        pressure.resume()
        defer {
            pressure.cancel()
            watcher.cancel()
            timer.cancel()
            continuation.finish()
        }
        var reporter = WaitReporter(pool: options.pool)
        var folderWait = folderWaited
        var wakes = wake.makeAsyncIterator()
        while true {
            let result: AdmissionResult
            let budget = store.budget(pool: options.pool, environment: environment)
            do {
                let memory = MemoryGate.level(pool: options.pool, environment: environment)
                result = try held.tryAdmit(budget: budget, now: Date(), memory: memory, grace: reapGrace)
            } catch {
                return .failed(error)
            }
            var heldAt: MemoryPressure?
            if case .waitingForMemory(let level, _, _, _) = result { heldAt = level }
            if memoryHold.attempt(heldAt: heldAt, now: .now), let heldAt {
                memoryHold.sample(MemorySampler.usage(level: heldAt, store: store))
            }
            if result == .admitted { return .admitted(budget: budget, folderWait: folderWait) }
            switch result {
            case .waitingForFolder, .waitingForOutsideBuild: folderWait = true
            default: break
            }
            if let lease, (try? devices.slotHoldingWaiter(for: lease.udids)) == true {
                _ = memoryHold.attempt(heldAt: nil, now: .now)  // the device wait that follows is not a memory hold
                return .yielded(folderWait: folderWait)
            }
            if let line = reporter.line(for: result, now: Date()) {
                Console.error(line)
                timeline?.event(TimelineEvent(at: Date(), kind: .wait, message: line))
                // Once, and only when it will wait (#1008): what to do instead of killing and retrying.
                if !hinted, ContinuousClock.now < deadline {
                    hinted = true
                    Console.error(WaitMessage.queuedHint)
                }
            }
            if ContinuousClock.now >= deadline {
                switch result {
                case .waitingForMemory(let level, _, _, _): return .gaveUp(memory: level, folder: nil)
                case .waitingForFolder(let folder, _), .waitingForOutsideBuild(let folder, _): return .gaveUp(memory: nil, folder: folder)
                default: return .gaveUp(memory: nil, folder: nil)
                }
            }
            _ = await wakes.next()
        }
    }

    /// How long past its `maxRun` another holder may run before our sweeps reap it (`XCSLOT_REAP_GRACE`, test hook).
    private var reapGrace: TimeInterval { WatchdogEnvironment.reapGrace(environment) }

    /// The store is unusable: say so and run the command unqueued (spec: fail-open).
    private func failOpen(_ error: any Error, lease: DeviceLease?) -> Int32 {
        Console.error("xcslot: queue unavailable (\(error.reason)), running unqueued")
        return runUnqueued(lease)
    }

    private func childEnvironment(ticket: Ticket, jobs: Int, lease: DeviceLease?, timeline: TimelineRecorder?) -> [String: String] {
        var child = environment
        child[BuildState.folderVariable] = nil
        child[RunReport.variable] = nil
        child[TestReport.variable] = nil
        child[TestRerun.linkVariable] = nil
        // Without a timeline of our own, a nested run's parent is our ticket, never an outer run's timeline.
        child[Timeline.idVariable] = timeline?.id
        if let lease {
            child["XCSLOT_DEVICES"] = DevicePlan.environmentValue(inherited: environment["XCSLOT_DEVICES"], adding: lease.udids)
        }
        child["XCSLOT_TICKET"] = "\(ticket.pool):\(ticket.seq)"
        child["XCSLOT_POOL"] = ticket.pool
        let held = environment["XCSLOT_HELD"] ?? ""
        child["XCSLOT_HELD"] = held.isEmpty ? ticket.pool : "\(held):\(ticket.pool)"
        child["XCSLOT_JOBS"] = "\(jobs)"
        return child
    }

    /// `XCSLOT_JOBS`: the ticket's share, capped in the `xcode` pool by "cores per build" (#1299), read at admission; `budget` is the
    /// admitting attempt's. Other pools' budgets aren't CPU shares (`tests` is 64), so they get no cap.
    private func jobs(ticket: Ticket, used: Int, budget: Int, store: SlotStore) -> Int {
        let cores = PoolConfig.cores()
        let cap = ticket.pool == PoolConfig.xcodePool
            ? JobsHint.cap(
                store.coresPerBuild(environment: environment), cores: cores, weight: ticket.weight,
                budget: budget)
            : nil
        return JobsHint.jobs(cores: cores, weight: ticket.weight, used: used, cap: cap)
    }

    /// Without `--label`: the command's base name and arguments, at most 40 characters.
    static func defaultLabel(_ command: [String]) -> String {
        let words = [URL(fileURLWithPath: command[0]).lastPathComponent] + command.dropFirst()
        let text = words.joined(separator: " ")
        return text.count > 40 ? String(text.prefix(39)) + "…" : text
    }
}
