import Darwin
import Dispatch
import Foundation
import Slots
import Synchronization

/// Drives `WatchdogState` for a running child on its own thread: samples activity (tree CPU, tree pids, output marker)
/// every `sampleInterval` while the idle watchdog is on, publishes activity on the held ticket (mtime), and at the run
/// cap or after `maxIdle` without activity writes a hang report and kills the job (SIGTERM group + descendants,
/// `killGrace`, SIGKILL survivors). `supervise` calls `finish()` once the child's exit is seen and before reaping it, so
/// the kill never races a recycled pid/pgid. Not created at all when both limits are off.
final class RunWatchdog: Sendable {
    struct Settings {
        var maxRun: Duration?
        var maxIdle: Duration?
        var sampleInterval: Double
        var killGrace: Double
        var heartbeat: Double
        var sampleTool: String
        var hangsDir: URL
        var signalsAtDefault: [Int32]

        init(options: RunOptions, environment: [String: String], storeRoot: URL, relayed: [Int32]) {
            maxRun = options.maxRun
            maxIdle = options.maxIdle
            sampleInterval = WatchdogEnvironment.sampleInterval(environment)
            killGrace = WatchdogEnvironment.killGrace(environment)
            heartbeat = WatchdogEnvironment.heartbeatInterval(environment)
            sampleTool = WatchdogEnvironment.sampleTool(environment)
            hangsDir = storeRoot.appending(path: "hangs", directoryHint: .isDirectory)
            signalsAtDefault = relayed
        }
    }

    private struct Shared {
        var state: WatchdogState
        var stopped = false
        var verdict: WatchdogVerdict?
        /// The stall report (first test time limit) is written once per run.
        var stallCaptured = false
    }

    let settings: Settings
    private let held: HeldTicket
    private let output: OutputMonitor
    private let timeline: TimelineRecorder?
    private let clock = SuspendingClock()
    private let origin: SuspendingClock.Instant
    private let shared: Mutex<Shared>
    private let wake = DispatchSemaphore(value: 0)
    private let done = DispatchSemaphore(value: 0)
    private let child = Atomic<Int32>(0)

    /// Nil when both limits are off (no thread, no timers).
    init?(settings: Settings, held: HeldTicket, output: OutputMonitor, timeline: TimelineRecorder? = nil) {
        let state = WatchdogState(maxRun: settings.maxRun, maxIdle: settings.maxIdle, start: 0)
        guard !state.isDisabled else { return nil }
        self.settings = settings
        self.held = held
        self.output = output
        self.timeline = timeline
        origin = clock.now
        shared = Mutex(Shared(state: state))
    }

    var samplesActivity: Bool { shared.withLock { $0.state.samplesActivity } }

    private func now() -> Double {
        let elapsed = origin.duration(to: clock.now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// Starts watching `pid` (just spawned: the run clock starts now).
    func start(child pid: pid_t) {
        child.store(pid, ordering: .relaxed)
        let start = now()
        shared.withLock { $0.state = WatchdogState(maxRun: settings.maxRun, maxIdle: settings.maxIdle, start: start) }
        let thread = Thread { [self] in
            var block = sigset_t()
            sigemptyset(&block)
            sigaddset(&block, SIGPIPE)  // a closed stderr must not kill xcslot before it kills the job
            pthread_sigmask(SIG_BLOCK, &block, nil)
            run(pid)
            done.signal()
        }
        thread.name = "xcslot.watchdog"
        thread.start()
    }

    /// `xcslot` is about to stop itself with its job (Ctrl-Z): clocks stop until `resume`.
    func suspend() {
        let at = now()
        shared.withLock { $0.state.suspend(at: at) }
        wake.signal()
    }

    func resume() {
        let at = now()
        shared.withLock { $0.state.resume(at: at) }
        wake.signal()
    }

    /// Stops the watchdog, waiting for a kill in progress; returns why it killed the job, if it did. Call before
    /// reaping the child. Idempotent.
    @discardableResult
    func finish() -> WatchdogVerdict? {
        let first = shared.withLock { shared in
            defer { shared.stopped = true }
            return !shared.stopped
        }
        if first, child.load(ordering: .relaxed) != 0 {
            wake.signal()
            // Bounded: diagnostics (stderr 3 s + samples 10 s) + kill grace, with slack; never forever (an external reap
            // of the child leaves `hasExited` false and the thread would only end through its own deadlines).
            _ = done.wait(timeout: .now() + .nanoseconds(Int((HangDiagnostics.sampleWall + 3 + settings.killGrace + 15) * 1e9)))
        }
        return shared.withLock { $0.verdict }
    }

    var verdict: WatchdogVerdict? { shared.withLock { $0.verdict } }

    // MARK: - Thread

    private func run(_ pid: pid_t) {
        var nextBeat = now() + settings.heartbeat
        while true {
            let (stopped, wakeAt) = shared.withLock { ($0.stopped, $0.state.nextWake(after: now(), sampleInterval: settings.sampleInterval)) }
            if stopped { return }
            // Always wake for the heartbeat (all modes): a holder that is alive but whose clocks paused (system sleep,
            // stopped job) must not look stuck to the overdue reaper.
            let delay = min(max(0, (wakeAt ?? .infinity) - now()), max(0, nextBeat - now()))
            _ = wake.wait(timeout: .now() + .nanoseconds(Int(min(delay, 86_400) * 1e9)))
            if shared.withLock({ $0.stopped }) { return }
            if now() >= nextBeat {
                try? held.heartbeat()
                nextBeat = now() + settings.heartbeat
            }
            guard tick(pid) else { return }
        }
    }

    /// One sample/check. False when the watchdog is done (killed the job, or the child already exited).
    private func tick(_ pid: pid_t) -> Bool {
        if Self.hasExited(pid) { return false }
        if samplesActivity {
            let sample = ActivitySample(cpu: ProcessTree.cpuSample(root: pid), output: output.marker())
            let at = now()
            let publish: Double? = shared.withLock { shared in
                shared.state.record(sample, at: at)
                return shared.state.publication(at: at)
            }
            if let publish { try? held.touchActivity(at: Date(timeIntervalSinceNow: publish - now())) }
            captureStallIfTimedOut(pid)
        }
        let at = now()
        guard let verdict = shared.withLock({ $0.stopped ? nil : $0.state.verdict(at: at) }) else { return true }
        if Self.hasExited(pid) { return false }
        kill(pid, verdict: verdict)
        return false
    }

    /// Once the output first shows a test time limit, a stall report (tree, output, samples; `HangReport.stallReason`)
    /// without a kill (#496). Once per run, on this thread: that one tick's verdict waits for the capture (<= ~13 s).
    private func captureStallIfTimedOut(_ pid: pid_t) {
        guard !shared.withLock({ $0.stallCaptured }), output.sawTimeLimit() else { return }
        shared.withLock { $0.stallCaptured = true }
        let report = HangDiagnostics(settings: settings, ticket: held.ticket, childPid: pid)
            .captureStall(tree: ProcessTree.snapshot(root: pid), output: output.summary())
        timeline?.event(TimelineEvent(at: Date(), kind: .stall, path: report?.path))
    }

    /// The child's exit is already pending (not reaped: `supervise` waits for us before reaping).
    static func hasExited(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }

    // MARK: - Kill

    private func kill(_ pid: pid_t, verdict: WatchdogVerdict) {
        let tree = ProcessTree.snapshot(root: pid)
        let report = HangDiagnostics(settings: settings, ticket: held.ticket, childPid: pid).capture(verdict: verdict, tree: tree, output: output.summary())
        // The diagnostics take seconds: a child that exited meanwhile keeps its own status (report stays, no hang event).
        if Self.hasExited(pid) { return }
        timeline?.event(TimelineEvent(at: Date(), kind: .hang, message: verdict.message, path: report?.path))
        shared.withLock { $0.verdict = verdict }
        var targets = Set(tree.compactMap { ProcessTree.identity($0.pid) })
        func signalAll(_ sig: Int32) {
            for identity in targets where ProcessTree.isAlive(identity) { Darwin.kill(identity.pid, sig) }
        }
        // Diagnostics can take seconds: processes forked since the snapshot are targets too.
        targets.formUnion(ProcessTree.pids(root: pid).compactMap(ProcessTree.identity))
        Darwin.kill(-pid, SIGTERM)
        signalAll(SIGTERM)
        Darwin.kill(-pid, SIGCONT)  // a stopped process must run to act on SIGTERM
        signalAll(SIGCONT)
        let deadline = now() + settings.killGrace
        while now() < deadline {
            // Children forked while dying are tracked too.
            if !Self.hasExited(pid) { targets.formUnion(ProcessTree.pids(root: pid).compactMap(ProcessTree.identity)) }
            if Self.hasExited(pid), !targets.contains(where: { $0.pid != pid && ProcessTree.isAlive($0) }) { return }
            usleep(50_000)
        }
        if !Self.hasExited(pid) { targets.formUnion(ProcessTree.pids(root: pid).compactMap(ProcessTree.identity)) }
        Darwin.kill(-pid, SIGKILL)
        signalAll(SIGKILL)
    }
}

/// Before a kill: the tree (+ unfinished tests) on stderr and in `<store>/hangs/<pool>-<seq>-<pid>-<stamp>.txt` with the
/// unfinished tests/suites, the last output and `sample` output of up to 8 processes (leaf-first, run in parallel, 10 s wall in total). Failures never block the kill.
struct HangDiagnostics {
    static let sampleWall: Double = 10
    static let reportRetention: TimeInterval = 14 * 24 * 3600

    let settings: RunWatchdog.Settings
    let ticket: Ticket
    let childPid: pid_t

    /// The report written, if any.
    @discardableResult
    func capture(verdict: WatchdogVerdict, tree: [TreeProcess], output: OutputLog.Summary?) -> URL? {
        let date = Date()
        sweepOldFiles(now: date)
        // One 3 s budget for all lines: a stalled stderr consumer delays the kill by at most that.
        let stderr = BoundedStderr(wall: 3)
        stderr.write(verdict.treeHeading(pool: ticket.pool, seq: ticket.seq))
        for line in HangReport.treeLines(tree) { stderr.write(line) }
        if let line = HangReport.unfinishedTestsLine(output) { stderr.write(line) }
        let file = settings.hangsDir.appending(path: HangReport.fileName(pool: ticket.pool, seq: ticket.seq, pid: ticket.pid, date: date))
        let text = HangReport.header(verdict: verdict, ticket: ticket, childPid: childPid, date: date, tree: tree)
            + HangReport.outputSections(output)
        do {
            try write(text, sampling: HangReport.sampleOrder(tree), of: tree, to: file)
            stderr.write("xcslot: hang report: \(file.path)")
            return file
        } catch {
            stderr.write("xcslot: hang report not written (\(error.localizedDescription))")
            return nil
        }
    }

    /// The stall report: `stall-<hang report name>` with `HangReport.stallReason`, and one stderr line naming it. The
    /// job keeps running.
    @discardableResult
    func captureStall(tree: [TreeProcess], output: OutputLog.Summary?) -> URL? {
        let date = Date()
        sweepOldFiles(now: date)
        let stderr = BoundedStderr(wall: 3)
        let file = settings.hangsDir.appending(path: HangReport.stallFileName(pool: ticket.pool, seq: ticket.seq, pid: ticket.pid, date: date))
        let text = HangReport.header(reason: HangReport.stallReason, ticket: ticket, childPid: childPid, date: date, tree: tree)
            + HangReport.outputSections(output)
        do {
            try write(text, sampling: HangReport.stallSampleOrder(tree), of: tree, to: file)
            stderr.write("xcslot: \(ticket.pool):\(ticket.seq) a test exceeded its time limit; stall report: \(file.path)")
            return file
        } catch {
            stderr.write("xcslot: stall report not written (\(error.localizedDescription))")
            return nil
        }
    }

    /// `text` plus a `sample` section per pid of `pids` (processes of `tree`), written to `file`.
    private func write(_ text: String, sampling pids: [Int32], of tree: [TreeProcess], to file: URL) throws {
        try FileManager.default.createDirectory(at: settings.hangsDir, withIntermediateDirectories: true)
        var text = text
        let names = Dictionary(tree.map { ($0.pid, $0.name) }, uniquingKeysWith: { first, _ in first })
        for (pid, output) in samples(pids) {
            text += HangReport.sampleSection(pid: pid, name: names[pid] ?? "?", output: output)
        }
        try Data(text.utf8).write(to: file)
    }

    /// Temp files of crashed captures (`.tmp-sample-*`, older than 60 s) and hang reports older than 14 days go.
    private func sweepOldFiles(now: Date) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: settings.hangsDir.path)) ?? []
        for name in names {
            let limit: TimeInterval
            if name.hasPrefix(".tmp-sample-") {
                limit = 60
            } else if name.hasSuffix(".txt") {
                limit = Self.reportRetention
            } else {
                continue
            }
            let path = settings.hangsDir.appending(path: name).path
            let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
            if let modified, now.timeIntervalSince(modified) > limit { _ = Darwin.unlink(path) }
        }
    }

    /// `sample <pid> 1 -file <tmp>` for each pid at once; whatever finished within `sampleWall` (nil = failed or late).
    private func samples(_ pids: [Int32]) -> [(Int32, String?)] {
        let running: [(pid: Int32, tool: pid_t?, file: URL)] = pids.map { pid in
            let file = settings.hangsDir.appending(path: ".tmp-sample-\(pid)-\(UUID().uuidString)")
            return (pid, spawn([settings.sampleTool, "\(pid)", "1", "-file", file.path]), file)
        }
        let deadline = Date().addingTimeInterval(Self.sampleWall)
        var status: [pid_t: Int32] = [:]
        var pending = Set(running.compactMap(\.tool))
        while !pending.isEmpty, Date() < deadline {
            for tool in pending {
                var code: Int32 = 0
                if waitpid(tool, &code, WNOHANG) == tool {
                    status[tool] = code
                    pending.remove(tool)
                }
            }
            if !pending.isEmpty { usleep(50_000) }
        }
        for tool in pending {
            Darwin.kill(tool, SIGKILL)
            var code: Int32 = 0
            while waitpid(tool, &code, 0) < 0, errno == EINTR {}
        }
        return running.map { entry in
            defer { _ = Darwin.unlink(entry.file.path) }
            guard let tool = entry.tool, status[tool] == 0 else { return (entry.pid, nil) }
            let data = (try? FileHandle(forReadingFrom: entry.file)).flatMap { handle in
                defer { try? handle.close() }
                return try? handle.read(upToCount: 4 << 20)
            }
            return (entry.pid, data.map { String(decoding: $0, as: UTF8.self) })
        }
    }

    /// `argv` with stdio on /dev/null, no other fds, default signals, nothing blocked. Nil if it can't start.
    private func spawn(_ argv: [String]) -> pid_t? {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for sig in settings.signalsAtDefault + [SIGPIPE] { sigaddset(&defaults, sig) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let cArgv = argv.map { strdup($0) } + [nil]
        defer { cArgv.forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, argv[0], &actions, &attributes, cArgv, environ) == 0 ? pid : nil
    }
}
