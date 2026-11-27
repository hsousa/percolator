import Darwin
import Dispatch
import Foundation
import Synchronization

struct SideRun {
    var command: [String]
    var environment: [String: String]
}

/// The two sides' children: signals go to their process groups. At once, the second one's output is held in files and
/// written out when both are done.
struct SidePair {
    let dispositions: SignalDispositions

    struct Outcome {
        var live: Int32
        var held: Int32
        /// The first signal we relayed.
        var signal: Int32?
    }

    /// One after the other, both streaming; a signal starts no second child.
    func takeTurns(live: SideRun, held: SideRun) -> Outcome {
        let relay = GroupRelay(signals: dispositions.active)
        defer { relay.uninstall() }
        let liveStatus = wait(spawn(live, redirect: [], relay: relay), relay: relay)
        let heldStatus = wait(spawn(held, redirect: [], relay: relay), relay: relay)
        return Outcome(live: liveStatus, held: heldStatus, signal: relay.received)
    }

    func run(live: SideRun, held: SideRun, scratch: URL) -> Outcome {
        let relay = GroupRelay(signals: dispositions.active)
        defer { relay.uninstall() }
        let files = ["held.out", "held.err"].map { scratch.appending(path: $0).path }
        let fds = files.map { open($0, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600) }
        // Without a file to hold it, that stream goes straight out.
        let redirect = zip(fds, [Int32(1), 2]).filter { $0.0 >= 0 }.map { (source: $0.0, target: $0.1) }
        let first = spawn(live, redirect: [], relay: relay)
        let second = spawn(held, redirect: redirect, relay: relay)
        fds.filter { $0 >= 0 }.forEach { _ = close($0) }
        let liveStatus = wait(first, relay: relay)
        let heldStatus = wait(second, relay: relay)
        // A reader that went away must not end us before the bundles are merged.
        signal(SIGPIPE, SIG_IGN)
        for (path, target) in zip(files, [FileHandle.standardOutput, FileHandle.standardError]) {
            guard let file = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? file.close() }
            while let chunk = try? file.read(upToCount: 1 << 16), !chunk.isEmpty {
                // A reader that went away doesn't change the run's status.
                if (try? target.write(contentsOf: chunk)) == nil { break }
            }
        }
        return Outcome(live: liveStatus, held: heldStatus, signal: relay.received)
    }

    private enum Child {
        case running(pid_t)
        case ended(Int32)
    }

    private func spawn(_ side: SideRun, redirect: [(source: Int32, target: Int32)], relay: GroupRelay) -> Child {
        do {
            let pid = try relay.start { () throws(ChildProcess.SpawnError) -> pid_t in
                try ChildProcess.spawn(
                    side.command, environment: side.environment, defaults: relay.signals, mask: dispositions.inheritedMask,
                    inherit: dispositions.openStandardFds, suspended: false, redirect: redirect
                )
            }
            return pid.map { .running($0) } ?? .ended(128 + (relay.received ?? SIGTERM))
        } catch {
            Console.error(error.message)
            return .ended(error.exitCode)
        }
    }

    private func wait(_ child: Child, relay: GroupRelay) -> Int32 {
        switch child {
        case .ended(let status): status
        case .running(let pid): ChildProcess.supervise(pid, terminal: nil, suspended: false) { relay.forget(pid) }.status
        }
    }
}

/// `SignalRelay` for several children: no signal starts a new one, and none is sent to one about to be reaped.
private final class GroupRelay: Sendable {
    private struct State {
        var pids: [pid_t] = []
        var received: Int32?
    }

    let signals: [Int32]
    private let state = Mutex(State())
    private let sources: Mutex<[any DispatchSourceSignal]> = Mutex([])
    private let queue = DispatchQueue(label: "xcslot.signals.pair")

    init(signals: [Int32]) {
        self.signals = signals
        var installed: [any DispatchSourceSignal] = []
        for sig in signals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [weak self] in self?.handle(sig) }
            source.resume()
            installed.append(source)
        }
        sources.withLock { $0 = installed }
    }

    var received: Int32? { state.withLock { $0.received } }

    private func handle(_ sig: Int32) {
        state.withLock { state in
            state.received = state.received ?? sig
            for pid in state.pids {
                kill(-pid, sig)
                kill(-pid, SIGCONT)
            }
        }
    }

    /// nil = a signal came first: nothing was started.
    func start<E: Error>(_ start: () throws(E) -> pid_t) throws(E) -> pid_t? {
        try state.withLock { (state: inout State) throws(E) -> pid_t? in
            guard state.received == nil else { return nil }
            let pid = try start()
            state.pids.append(pid)
            return pid
        }
    }

    func forget(_ pid: pid_t) { state.withLock { $0.pids.removeAll { $0 == pid } } }

    func uninstall() {
        sources.withLock { all in
            all.forEach { $0.cancel() }
            all = []
        }
        for sig in signals { signal(sig, SIG_DFL) }
    }
}
