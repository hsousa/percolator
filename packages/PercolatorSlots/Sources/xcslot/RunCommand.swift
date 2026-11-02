import Darwin
import Foundation
import Slots

/// `xcslot run` (spec §1 CLI): queue, wait (change-driven wait lines), spawn the child in its own process group with
/// `XCSLOT_*` env, relay signals, release, exit with the child's status. Unqueued paths `exec` the command.
struct RunCommand {
    let options: RunOptions
    let environment: [String: String]
    let dispositions: SignalDispositions

    func execute() async -> Int32 {
        if environment["XCSLOT_DISABLE"] == "1" { return ChildProcess.exec(options.command, mask: dispositions.inheritedMask) }
        switch Nesting.decide(pool: options.pool, environment: environment) {
        case .passthrough: return ChildProcess.exec(options.command, mask: dispositions.inheritedMask)
        case .refuse(let message):
            Console.error(message)
            return ExitCode.usage
        case .acquire: break
        }
        // Queued path only, and only when the variable was actually consulted (no --max-wait / --no-wait).
        if let ignored = options.ignoredMaxWait { Console.error(CLIParse.invalidMaxWaitWarning(ignored)) }

        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        let held: HeldTicket
        do {
            held = try store.enqueue(
                pool: options.pool, weight: options.weight, identity: WorkspaceIdentity.detect(from: Paths.currentDirectory),
                label: options.label ?? Self.defaultLabel(options.command), command: options.command
            )
        } catch {
            return failOpen(error)
        }
        let budget = store.budget(pool: options.pool, environment: environment)
        let relay = SignalRelay(waiting: held, signals: dispositions.active)

        let start = Date()
        switch await waitForAdmission(held, budget: budget) {
        case .admitted: break
        case .gaveUp:
            relay.finish()
            held.release()
            Console.error(WaitMessage.gaveUp(pool: options.pool, after: options.maxWait ?? CLIParse.defaultMaxWait))
            return ExitCode.gaveUp
        case .failed(let error):
            relay.uninstall()
            held.release()
            return failOpen(error)
        }
        let waited = Date().timeIntervalSince(start)
        if waited >= 1 { Console.error(WaitMessage.running(after: waited)) }

        let childEnvironment = childEnvironment(ticket: held.ticket, budget: budget)
        // With a controlling terminal: shell-like job control. The initial hand-off (spawned suspended so it gets the
        // terminal before running) only for an interactive run: stdin a tty and we its foreground group. Otherwise the
        // terminal moves only when the child stops on it (see `supervise`). No terminal (agents/CI): a background
        // group reached via the relay.
        let terminal = Terminal.open()
        let suspended = isatty(0) == 1 && terminal?.isForeground == true
        let pid: pid_t
        do {
            pid = try relay.start { () throws(ChildProcess.SpawnError) -> pid_t in
                try ChildProcess.spawn(
                    options.command, environment: childEnvironment, defaults: relay.signals,
                    mask: dispositions.inheritedMask, inherit: dispositions.openStandardFds, suspended: suspended
                )
            }
        } catch {
            relay.finish()
            held.release()
            Console.error(error.message)
            return error.exitCode
        }
        let outcome = ChildProcess.supervise(pid, terminal: terminal, suspended: suspended) { relay.finish() }
        held.release()
        if let sig = outcome.cooperativeSignal { ChildProcess.propagateTerminalSignal(sig) }
        return outcome.status
    }

    enum WaitOutcome {
        case admitted
        case gaveUp
        case failed(any Error)
    }

    /// `tryAdmit` on every store change (vnode watch + 2 s tick) until admitted or `maxWait` passes. Wait lines only
    /// when holders, position or usage change.
    private func waitForAdmission(_ held: HeldTicket, budget: Int) async -> WaitOutcome {
        let maxWait = options.maxWait ?? CLIParse.defaultMaxWait
        let deadline = ContinuousClock.now + maxWait
        let (wake, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watcher = Task.detached {
            for await _ in held.changes { continuation.yield() }
        }
        let timer = Task.detached {
            try? await Task.sleep(until: deadline)
            continuation.yield()
        }
        defer {
            watcher.cancel()
            timer.cancel()
            continuation.finish()
        }
        var reporter = WaitReporter(pool: options.pool)
        var wakes = wake.makeAsyncIterator()
        while true {
            let result: AdmissionResult
            do {
                result = try held.tryAdmit(budget: budget, now: Date())
            } catch {
                return .failed(error)
            }
            if result == .admitted { return .admitted }
            if let line = reporter.line(for: result, now: Date()) { Console.error(line) }
            if ContinuousClock.now >= deadline { return .gaveUp }
            _ = await wakes.next()
        }
    }

    /// The store is unusable: say so and run the command unqueued (spec: fail-open).
    private func failOpen(_ error: any Error) -> Int32 {
        Console.error("xcslot: queue unavailable (\(error.reason)), running unqueued")
        return ChildProcess.exec(options.command, mask: dispositions.inheritedMask)
    }

    private func childEnvironment(ticket: Ticket, budget: Int) -> [String: String] {
        var child = environment
        child["XCSLOT_TICKET"] = "\(ticket.pool):\(ticket.seq)"
        child["XCSLOT_POOL"] = ticket.pool
        let held = environment["XCSLOT_HELD"] ?? ""
        child["XCSLOT_HELD"] = held.isEmpty ? ticket.pool : "\(held):\(ticket.pool)"
        child["XCSLOT_JOBS"] = "\(JobsHint.jobs(cores: ProcessInfo.processInfo.activeProcessorCount, weight: ticket.weight, budget: budget))"
        return child
    }

    /// Without `--label`: the command's base name and arguments, at most 40 characters.
    static func defaultLabel(_ command: [String]) -> String {
        let words = [URL(fileURLWithPath: command[0]).lastPathComponent] + command.dropFirst()
        let text = words.joined(separator: " ")
        return text.count > 40 ? String(text.prefix(39)) + "…" : text
    }
}
