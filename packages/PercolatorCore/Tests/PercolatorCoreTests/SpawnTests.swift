import Darwin
import Foundation
import Testing

@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SpawnTests {
    @Test func checkPassesZeroAndThrowsErrno() throws {
        try Spawn.check(0)
        #expect(throws: ManagedProcessError.spawnFailed(errno: EACCES)) { try Spawn.check(EACCES) }
    }

    @Test func checkSystemThrowsCurrentErrnoOnMinusOne() {
        errno = ENOENT
        #expect(throws: ManagedProcessError.spawnFailed(errno: ENOENT)) { try Spawn.checkSystem(-1) }
    }

    @Test func checkSystemPassesValuesThrough() throws {
        #expect(try Spawn.checkSystem(0) == 0)
        #expect(try Spawn.checkSystem(7) == 7)
    }

    @Test func withCStringsBuildsNilTerminatedArray() {
        let seen = Spawn.withCStrings(["a", "bc"]) { pointers in
            (pointers.count, pointers.dropLast().map { String(cString: $0!) }, pointers.last! == nil)
        }
        #expect(seen.0 == 3)
        #expect(seen.1 == ["a", "bc"])
        #expect(seen.2)
    }

    @Test func withCStringsEmptyIsJustTerminator() {
        let count = Spawn.withCStrings([]) { pointers in
            #expect(pointers.first! == nil)
            return pointers.count
        }
        #expect(count == 1)
    }

    @Test func withCStringsPropagatesThrownError() {
        struct Boom: Error {}
        #expect(throws: Boom.self) { try Spawn.withCStrings(["x"]) { _ in throw Boom() } }
    }

    @Test func environmentKeepsEqualsInValue() {
        #expect(Spawn.environmentStrings(["K": "a=b=c", "E": ""]).sorted() == ["E=", "K=a=b=c"])
        #expect(Spawn.environmentStrings([:]).isEmpty)
    }

    @Test func resetSignalsAreTheNine() {
        #expect(Set(Spawn.resetSignals) == [SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGALRM, SIGTERM, SIGCHLD, SIGUSR1, SIGUSR2])
        #expect(Spawn.resetSignals.count == 9)
    }

    /// Spawns `perl` with its stdout on a pipe, with SIGUSR2 ignored and SIGUSR1 blocked in the caller (restored afterwards)
    /// so the reset/empty-mask behaviour is observable, and returns what the child printed.
    private func runPerl(_ script: String, environment: [String: String]) async throws -> String {
        // Everything from creating the pipe to restoring SIGUSR2 runs under `SpawnGate`, as `ManagedProcess.makePipes` does:
        // - both ends are CLOEXEC before any other gated spawn can run, so none inherits them (a leaked write end would
        //   keep this read from ever seeing EOF); the adddup2 action still gives the child its stdout.
        // - `signal(SIGUSR2, SIG_IGN)` is process-wide and an ignored disposition survives exec: inside the gate no other
        //   gated spawn (`ProcessRunner`'s `Process.run()`, `ManagedProcess`, `PTYProcess` setup) starts a child that
        //   inherits it, and the previous handler is back before the gate opens. (The SIGUSR1 block is per thread.)
        let (pid, readEnd) = try SpawnGate.withLock { () throws -> (pid_t, Int32) in
            var fds: [Int32] = [-1, -1]
            try Spawn.checkSystem(pipe(&fds))
            let previous = signal(SIGUSR2, SIG_IGN)
            var blocked = sigset_t()
            sigemptyset(&blocked)
            sigaddset(&blocked, SIGUSR1)
            var oldMask = sigset_t()
            pthread_sigmask(SIG_BLOCK, &blocked, &oldMask)
            defer {
                pthread_sigmask(SIG_SETMASK, &oldMask, nil)
                signal(SIGUSR2, previous)
                close(fds[1])
            }
            do {
                for end in fds { try Spawn.checkSystem(fcntl(end, F_SETFD, FD_CLOEXEC)) }
                let pid = try Spawn.spawn(
                    path: "/usr/bin/perl", arguments: ["perl", "-MPOSIX", "-e", script], environment: environment,
                    flags: POSIX_SPAWN_CLOEXEC_DEFAULT,
                    configureActions: { actions in
                        try Spawn.check(posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO))
                    })
                return (pid, fds[0])
            } catch {
                close(fds[0])
                throw error
            }
        }
        // The blocking read and the reap run off the cooperative pool and end with the test's time limit (#461, #469).
        let data = await untilCancelled {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
                Thread.detachNewThread {
                    defer { close(readEnd) }
                    var data = Data()
                    var chunk = [UInt8](repeating: 0, count: 1024)
                    while true {
                        let count = read(readEnd, &chunk, chunk.count)
                        if count < 0, errno == EINTR { continue }
                        guard count > 0 else { break }
                        data.append(contentsOf: chunk[0 ..< count])
                    }
                    continuation.resume(returning: data)
                }
            }
        } ?? Data()
        let status = await reapChild(pid)
        #expect(status.map { Termination(waitStatus: $0) } == .exited(0))
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    @Test(.timeLimit(.minutes(1)))
    func spawnedChildGetsEnvironmentDefaultSignalsAndEmptyMask() async throws {
        let script = """
        $s = POSIX::SigSet->new; sigprocmask(SIG_BLOCK, undef, $s);
        print "mask=", join(",", grep { $s->ismember($_) } 1 .. 31), "\\n";
        print "sig=", join(",", map { "$_:" . (defined $SIG{$_} ? $SIG{$_} : "default") } qw(HUP INT QUIT PIPE ALRM TERM CHLD USR1 USR2)), "\\n";
        print "env=$ENV{PERCOLATOR_SPAWN_TEST}\\n";
        print "keys=", join(",", sort keys %ENV), "\\n";
        """
        let output = try await runPerl(script, environment: ["PERCOLATOR_SPAWN_TEST": "a=b=c"])
        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines.contains("mask="))
        #expect(lines.contains("sig=HUP:default,INT:default,QUIT:default,PIPE:default,ALRM:default,TERM:default,CHLD:default,USR1:default,USR2:default"))
        #expect(lines.contains("env=a=b=c"))
        // perl may add its own variables (e.g. none expected); the one given must be present and nothing inherited.
        let keys = lines.first { $0.hasPrefix("keys=") } ?? ""
        #expect(keys.contains("PERCOLATOR_SPAWN_TEST"))
        #expect(!keys.contains("HOME"))
    }

    /// Only the ordering is observable here (attributes are configured after actions, so a throwing actions closure
    /// skips them and the error reaches the caller); that no child was spawned follows from `Spawn.spawn`'s structure.
    @Test func configureActionsErrorPropagatesAndSkipsAttributes() {
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try Spawn.spawn(
                path: "/usr/bin/true", arguments: ["true"], environment: ["A": "b"], flags: POSIX_SPAWN_CLOEXEC_DEFAULT,
                configureActions: { _ in throw Boom() },
                configureAttributes: { _ in Issue.record("attributes must not be configured after the actions failed") })
        }
    }

    @Test func configureAttributesErrorPropagates() {
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try Spawn.spawn(
                path: "/usr/bin/true", arguments: ["true"], environment: [:], flags: POSIX_SPAWN_CLOEXEC_DEFAULT,
                configureActions: { _ in }, configureAttributes: { _ in throw Boom() })
        }
    }

    @Test func spawnFailureReportsErrno() {
        #expect(throws: ManagedProcessError.spawnFailed(errno: ENOENT)) {
            try Spawn.spawn(path: "/nonexistent/percolator-spawn-test", arguments: ["x"], environment: [:], flags: POSIX_SPAWN_CLOEXEC_DEFAULT, configureActions: { _ in })
        }
    }
}
