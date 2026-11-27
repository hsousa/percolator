import Darwin
import Dispatch
import Foundation
import Slots
import Synchronization

/// The stage's children, one at a time, with its signals: a relayed signal goes to the running child's group and is
/// remembered, so no further step starts. After `cleanUp()` steps run regardless (a second Ctrl-C never leaves a clone).
final class VMSteps: Sendable {
    private struct State {
        var child: pid_t?
        var received: Int32?
        var cleaning = false
    }

    private let state = Mutex(State())
    private let sources = Mutex<[any DispatchSourceSignal]>([])
    private let environment: [String: String]
    private let dispositions: SignalDispositions

    init(environment: [String: String], dispositions: SignalDispositions) {
        self.environment = environment
        self.dispositions = dispositions
        // A consumer of our stdout that goes away must not end the stage before it cleans up.
        signal(SIGPIPE, SIG_IGN)
        let queue = DispatchQueue(label: "xcslot.vm.signals")
        let installed = dispositions.active.map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [weak self] in self?.received(sig) }
            source.resume()
            return source
        }
        sources.withLock { $0 = installed }
    }

    private func received(_ sig: Int32) {
        state.withLock { state in
            guard !state.cleaning else { return }
            state.received = sig
            if let child = state.child {
                kill(-child, sig)
                kill(-child, SIGCONT)
            }
        }
    }

    /// The signal that ended the run, if one did.
    var interrupted: Int32? { state.withLock { $0.received } }

    func cleanUp() { state.withLock { $0.cleaning = true } }

    /// Runs `argv` (stdin `/dev/null`, `stdout` redirected when given) to its end. 128+n without starting it once
    /// signal n arrived.
    @discardableResult
    func run(_ argv: [String], stdout: Int32? = nil, onStart: () -> Void = {}) -> Int32 {
        let null = open("/dev/null", O_RDWR | O_CLOEXEC)
        defer { if null >= 0 { close(null) } }
        var redirect = [(source: null, target: Int32(0))]
        if let stdout { redirect.append((source: stdout, target: 1)) }
        let started: Result<pid_t, ChildProcess.SpawnError>? = state.withLock { state -> Result<pid_t, ChildProcess.SpawnError>? in
            if state.received != nil, !state.cleaning { return nil }
            do throws(ChildProcess.SpawnError) {
                let pid = try ChildProcess.spawn(
                    argv, environment: environment, defaults: dispositions.active + [SIGPIPE], mask: dispositions.inheritedMask,
                    inherit: dispositions.openStandardFds, suspended: false, redirect: redirect
                )
                state.child = pid
                return .success(pid)
            } catch {
                return .failure(error)
            }
        }
        onStart()
        switch started {
        case nil: return 128 + (interrupted ?? SIGTERM)
        case .failure(let error):
            Console.error(error.message)
            return error.exitCode
        case .success(let pid):
            return ChildProcess.supervise(pid, terminal: nil, suspended: false) { state.withLock { $0.child = nil } }.status
        }
    }

    /// `run` with the child's stdout copied to ours and to `log`, and read for `GuestLog`.
    func runTeed(_ argv: [String], log: FileHandle) -> (status: Int32, log: GuestLog) {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            Console.error("xcslot: pipe: \(String(cString: strerror(errno)))")
            return (ExitCode.failure, GuestLog())
        }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        let (input, output) = (fds[0], fds[1])
        let reader = TeeReader()
        let status = run(argv, stdout: output) {
            // Our copy of the write end: the reader sees the end when the child's group closes its own.
            close(output)
            reader.start(input: input, log: log)
        }
        return (status, reader.finish())
    }
}

/// Copies a pipe to a log and stdout. Reading never waits for stdout (written on its own queue), so the log and the
/// verdict are whole even when our consumer stalls.
private final class TeeReader: Sendable {
    private let seen = Mutex(GuestLog())
    private let read = DispatchSemaphore(value: 0)
    private let forward = DispatchQueue(label: "xcslot.vm.stdout")

    func start(input: Int32, log: FileHandle) {
        Thread.detachNewThread { [self] in
            let handle = FileHandle(fileDescriptor: input, closeOnDealloc: true)
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                try? log.write(contentsOf: data)
                seen.withLock { $0.consume(data) }
                forward.async { try? FileHandle.standardOutput.write(contentsOf: data) }
            }
            read.signal()
        }
    }

    /// Bounded: a grandchild that outlived the step may keep the pipe open, and a consumer may never read again.
    func finish() -> GuestLog {
        _ = read.wait(timeout: .now() + .seconds(5))
        let written = DispatchSemaphore(value: 0)
        forward.async { written.signal() }
        _ = written.wait(timeout: .now() + .seconds(30))
        return seen.withLock { $0 }
    }
}
