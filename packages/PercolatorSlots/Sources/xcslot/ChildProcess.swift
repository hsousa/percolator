import Darwin
import Foundation
import Slots

/// Startup dispositions of the relayed signals. A signal ignored on entry (`nohup xcslot run …`) stays ignored: it is
/// neither relayed nor reset to default in the child.
struct SignalDispositions: Sendable {
    /// Signals `xcslot run` relays to the child's group.
    static let relayed: [Int32] = [SIGINT, SIGTERM, SIGHUP, SIGQUIT]

    let inheritedIgnored: Set<Int32>
    /// The main thread's mask on entry. Swift concurrency threads block every signal, and `exec`/spawn would pass the
    /// calling thread's mask on, so the child gets this one instead.
    let inheritedMask: sigset_t
    /// Which of fds 0–2 were open on entry (captured with the signals: same "as started" state). Only these are passed
    /// to the child: a closed slot may later be reused by one of our own `O_CLOEXEC` fds (a ticket lock), which must
    /// never leak into the child, and inheriting a closed fd fails the spawn with EBADF.
    let openStandardFds: [Int32]

    /// Call first thing on the main thread.
    static func capture() -> SignalDispositions {
        var ignored: Set<Int32> = []
        for sig in relayed {
            var old = sigaction()
            if sigaction(sig, nil, &old) == 0, unsafeBitCast(old.__sigaction_u.__sa_handler, to: Int.self) == 1 /* SIG_IGN */ {
                ignored.insert(sig)
            }
        }
        var mask = sigset_t()
        pthread_sigmask(SIG_SETMASK, nil, &mask)
        let open = (Int32(0)...2).filter { fcntl($0, F_GETFD) != -1 }
        return SignalDispositions(inheritedIgnored: ignored, inheritedMask: mask, openStandardFds: open)
    }

    /// Relayed signals that were not ignored on entry: the ones `xcslot` catches and the child gets at default.
    var active: [Int32] { Self.relayed.filter { !inheritedIgnored.contains($0) } }
}

/// The controlling terminal (`/dev/tty`, whatever fds 0–2 are), for shell-like job control. Agents/CI have none
/// (`open` fails), so they keep the plain background-group path.
final class Terminal: Sendable {
    let fd: Int32

    /// Nil without a controlling terminal. The fd is kept above 2 so a closed stdin/stdout/stderr slot is never filled
    /// (the child would inherit the terminal there).
    static func open() -> Terminal? {
        let fd = Darwin.open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard fd <= 2 else { return Terminal(fd: fd) }
        let high = fcntl(fd, F_DUPFD_CLOEXEC, 3)
        _ = Darwin.close(fd)
        return high >= 0 ? Terminal(fd: high) : nil
    }

    private init(fd: Int32) { self.fd = fd }

    deinit { _ = Darwin.close(fd) }

    /// Our process group owns the terminal right now.
    var isForeground: Bool { tcgetpgrp(fd) == getpgrp() }

    /// `tcsetpgrp` with SIGTTOU blocked on this thread (allowed even from a background group, no stop).
    func setForeground(_ pgid: pid_t) {
        var block = sigset_t(), old = sigset_t()
        sigemptyset(&block)
        sigaddset(&block, SIGTTOU)
        pthread_sigmask(SIG_BLOCK, &block, &old)
        _ = tcsetpgrp(fd, pgid)
        pthread_sigmask(SIG_SETMASK, &old, nil)
    }

    /// Hands the terminal to `pgid` only if we still own it (re-checked right before, so a Ctrl-Z/`bg` in between
    /// never makes us steal it from the shell).
    func handOff(to pgid: pid_t) -> Bool {
        guard isForeground else { return false }
        setForeground(pgid)
        return true
    }
}

/// Child management for `run`: `posix_spawnp` into a new process group, supervision (exit, stops, terminal hand-off),
/// and `execvp` for the unqueued paths (disable, passthrough, fail-open).
enum ChildProcess {
    struct SpawnError: Error {
        var command: String
        var code: Int32

        var exitCode: Int32 { code == ENOENT ? ExitCode.notFound : ExitCode.notExecutable }
        var message: String { "xcslot: \(command): \(String(cString: strerror(code)))" }
    }

    /// Spawns `argv` (PATH lookup) as the leader of a new process group: only fds 0–2 inherited, `defaults` at their
    /// default disposition, signal mask = `mask` (the one `xcslot` started with). `suspended` starts it stopped (resume
    /// with SIGCONT) so the terminal can be handed over before it runs. `redirect`: `source` dup'd onto `target` in the
    /// child (interposed output pipes) instead of inheriting `target`. `qos` `.utility`: `RunQoS.applyUtility`.
    static func spawn(
        _ argv: [String], environment: [String: String], defaults: [Int32], mask: sigset_t, inherit: [Int32], suspended: Bool,
        redirect: [(source: Int32, target: Int32)] = [], qos: RunQoS = .default
    ) throws(SpawnError) -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        if suspended { flags |= POSIX_SPAWN_START_SUSPENDED }
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaultSet = sigset_t()
        sigemptyset(&defaultSet)
        for sig in defaults { sigaddset(&defaultSet, sig) }
        posix_spawnattr_setsigdefault(&attributes, &defaultSet)
        var childMask = mask
        posix_spawnattr_setsigmask(&attributes, &childMask)
        if qos == .utility, !RunQoS.applyUtility(&attributes) { Console.error(RunQoS.clampUnavailableWarning) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        let redirected = Set(redirect.map(\.target))
        for fd in inherit where !redirected.contains(fd) { posix_spawn_file_actions_addinherit_np(&actions, fd) }
        for (source, target) in redirect { posix_spawn_file_actions_adddup2(&actions, source, target) }

        let code = withCStrings(argv) { cArgv in
            withCStrings(environment.map { "\($0.key)=\($0.value)" }) { cEnv in
                var pid: pid_t = 0
                let code = posix_spawnp(&pid, cArgv[0], &actions, &attributes, cArgv, cEnv)
                return code == 0 ? -pid : code
            }
        }
        guard code < 0 else { throw SpawnError(command: argv[0], code: code) }
        return -code
    }

    struct Outcome {
        /// Exit status, or 128+n when signal n killed the child.
        var status: Int32
        /// SIGINT/SIGQUIT that killed the child while it held the terminal (a real ^C/^\): the caller re-raises it on
        /// itself so its parent sees a signal death (bash then aborts the calling script, as without `xcslot`).
        var cooperativeSignal: Int32?
    }

    /// Waits for `pid` to exit. `beforeReap` runs once the exit is known but before the zombie is reaped, so signal
    /// forwarding stops while the pgid can't yet be recycled.
    /// With a controlling `terminal`, job control like a shell:
    /// - `suspended` (stdin a tty and we were foreground at spawn): hand the child the terminal, then resume it.
    /// - child stops while it has the terminal (Ctrl-Z): take the terminal back and stop ourselves, so the shell sees
    ///   the job stopped; on resume hand it back if we own it, SIGCONT the group.
    /// - child stops without it (SIGTTIN reading `/dev/tty` with stdin redirected): if we are foreground, hand it over
    ///   and SIGCONT; otherwise leave it stopped (never stop ourselves: a caller without job control would wedge).
    /// - exit: take the terminal back if we handed it over (also on the error path).
    /// Without a terminal a stopped child is just waited on (the relay sends SIGCONT after each forwarded signal, so a
    /// stop never wedges termination). Stops are consumed with `waitid(WSTOPPED|WNOHANG)`, which never reaps an exit.
    /// `watchdog` (run cap / idle) kills on its own thread; the child's death ends the wait like any exit. Its clocks
    /// stop while we stop ourselves, and it is finished (a kill in progress completes) before the reap.
    static func supervise(
        _ pid: pid_t, terminal: Terminal?, suspended: Bool, watchdog: RunWatchdog? = nil, beforeReap: () -> Void
    ) -> Outcome {
        var handedOff = false
        func reclaim() {
            guard handedOff, let terminal else { return }
            terminal.setForeground(getpgrp())
            handedOff = false
        }
        if suspended {
            handedOff = terminal?.handOff(to: pid) ?? false
            kill(pid, SIGCONT)
        }
        while true {
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WSTOPPED | WNOWAIT) != 0 {
                if errno == EINTR { continue }
                watchdog?.finish()
                reclaim()
                beforeReap()
                return Outcome(status: ExitCode.failure)
            }
            guard info.si_code == CLD_STOPPED else { break }
            var consumed = siginfo_t()
            _ = waitid(P_PID, id_t(pid), &consumed, WSTOPPED | WNOHANG)
            guard let terminal else { continue }
            if handedOff {
                reclaim()
                watchdog?.suspend()
                raise(SIGSTOP)  // `fg`/`bg` resumes us here
                watchdog?.resume()
                handedOff = terminal.handOff(to: pid)
                kill(-pid, SIGCONT)
            } else if terminal.handOff(to: pid) {
                handedOff = true
                kill(-pid, SIGCONT)
            }
        }
        watchdog?.finish()
        beforeReap()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        let heldTerminal = handedOff
        reclaim()
        let signal = status & 0x7F
        guard signal != 0 else { return Outcome(status: (status >> 8) & 0xFF) }
        let cooperative = heldTerminal && (signal == SIGINT || signal == SIGQUIT)
        return Outcome(status: 128 + signal, cooperativeSignal: cooperative ? signal : nil)
    }

    /// Replays a terminal ^C/^\ the child received while it held the terminal: `sig` to our whole process group (the
    /// terminal's foreground group again, as it was before the hand-off), which kills us too (default disposition,
    /// unblocked on this thread). A caller in our group without job control (`bash -c 'xcslot run …; next'`) gets it
    /// as it would have without `xcslot`, and aborts; bash 3.2 does not abort a list merely because a child died of
    /// SIGINT. Returns only if that somehow fails.
    static func propagateTerminalSignal(_ sig: Int32) {
        signal(sig, SIG_DFL)
        var set = sigset_t()
        sigemptyset(&set)
        sigaddset(&set, sig)
        pthread_sigmask(SIG_UNBLOCK, &set, nil)
        kill(0, sig)
        raise(sig)
    }

    /// Replaces this process with `argv`, with the signal mask `xcslot` started with (the calling thread may be a
    /// concurrency thread that blocks everything; `exec` keeps the caller's mask). Dispositions are as inherited (the
    /// fail-open path uninstalls the relay first). Returns only on failure, with the exit code to use after printing.
    static func exec(_ argv: [String], mask: sigset_t) -> Int32 {
        let code = withCStrings(argv) { cArgv in
            var restored = mask, previous = sigset_t()
            pthread_sigmask(SIG_SETMASK, &restored, &previous)
            execvp(cArgv[0], cArgv)
            let code = errno
            pthread_sigmask(SIG_SETMASK, &previous, nil)
            return code
        }
        let error = SpawnError(command: argv[0], code: code)
        Console.error(error.message)
        return error.exitCode
    }

    /// NUL-terminated C string array for `argv`/`envp`, valid only inside `body`.
    private static func withCStrings<T>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> T) -> T {
        let pointers = strings.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return body(pointers)
    }
}
