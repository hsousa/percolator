import Darwin
import Foundation
import Slots

/// `xcslot vm boot` (hidden): starts the clone headless and waits for the guest agent. `tart run` outlives this step
/// (its pid goes to a file; the stage stops it).
enum VMBoot {
    /// `XCSLOT_VM_BOOT_TIMEOUT`, seconds (240).
    static func timeout(_ environment: [String: String]) -> Double { seconds("XCSLOT_VM_BOOT_TIMEOUT", 240, environment) }

    /// The pid file's `<pid> <start>`.
    static func identity(_ text: String) -> ProcessTree.Identity? {
        let fields = text.split(separator: " ")
        guard fields.count == 2, let pid = pid_t(fields[0]), pid > 1, let start = UInt64(fields[1]) else { return nil }
        return ProcessTree.Identity(pid: pid, start: start)
    }

    /// Stops the clone `execute` started. `tart run` is not the caller's child (the boot step started it): if `tart stop`
    /// fails, it is killed, only while the pid file still names that process.
    static func stop(tart: String, clone: String, pidFile: URL) {
        let stopped = SimCommand.run(tart, ["stop", clone, "--timeout", "20"], timeout: 60)
        if stopped.status != 0, let text = try? String(contentsOf: pidFile, encoding: .utf8),
           let identity = identity(text), ProcessTree.isAlive(identity) {
            kill(identity.pid, SIGKILL)
        }
    }

    private static func seconds(_ key: String, _ fallback: Double, _ environment: [String: String]) -> Double {
        guard let value = environment[key].flatMap(Double.init), value > 0, value <= 86_400 else { return fallback }
        return value
    }

    static func execute(_ arguments: [String], environment: [String: String], dispositions: SignalDispositions) -> Int32 {
        var values: [String: String] = [:]
        var rest = arguments[...]
        while let argument = rest.popFirst() { values[argument] = rest.popFirst() }
        guard let tart = values["--tart"], let clone = values["--clone"], let log = values["--log"], let pidFile = values["--pid"] else {
            Console.error("xcslot: vm boot: run it as `xcslot vm test`")
            return ExitCode.usage
        }
        let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        let output = open(log, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        defer { for fd in [null, output] where fd >= 0 { close(fd) } }
        let pid: pid_t
        do {
            pid = try ChildProcess.spawn(
                [tart, "run", clone, "--no-graphics", "--no-audio", "--no-clipboard"], environment: environment,
                defaults: SignalDispositions.relayed, mask: dispositions.inheritedMask, inherit: [], suspended: false,
                redirect: [(source: null, target: 0), (source: output, target: 1), (source: output, target: 2)]
            )
        } catch {
            Console.error(error.message)
            return ExitCode.failure
        }
        // With its start time: a recycled pid is another process.
        if let started = ProcessTree.identity(pid)?.start {
            try? Data("\(pid) \(started)".utf8).write(to: URL(fileURLWithPath: pidFile))
        }
        let limit = timeout(environment), poll = seconds("XCSLOT_VM_POLL", 5, environment)
        let deadline = ContinuousClock.now + .seconds(limit)
        while ContinuousClock.now < deadline {
            let left = max(1, Int((deadline - ContinuousClock.now).components.seconds))
            if SimCommand.run(tart, ["exec", clone, "true"], timeout: left).status == 0 { return ExitCode.ok }
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid { break }
            Thread.sleep(forTimeInterval: poll)
        }
        let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        Console.error("xcslot: the VM did not come up; its log:\n\(text.suffix(4000))")
        return ExitCode.failure
    }
}
