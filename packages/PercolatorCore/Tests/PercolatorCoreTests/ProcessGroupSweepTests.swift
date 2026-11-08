import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Reaping what a crash left behind beyond live leaders: leaderless groups (by their members) and a PTY's job-control
/// children (by session). The unit tests inject process listings; the last two use real processes.
@Suite(.timeLimit(.minutes(1))) struct ProcessGroupSweepTests {
    private struct Rig {
        let temp: TempDir
        var file: URL { temp.url.appending(path: "process-groups.json") }
        init() throws { temp = try TempDir() }

        func ledger(
            bootTime: @escaping @Sendable () -> Int = { 1000 },
            startTime: @escaping @Sendable (pid_t) -> (sec: Int, usec: Int)? = { _ in (1000, 5) },
            groupMembers: @escaping @Sendable (pid_t) -> [ProcessGroupLedger.Member] = { _ in [] },
            sessionMembers: @escaping @Sendable (pid_t) -> [ProcessGroupLedger.Member] = { _ in [] },
            at time: TimeInterval = 2000
        ) -> ProcessGroupLedger {
            ProcessGroupLedger(
                url: file, bootTime: bootTime, startTime: startTime, groupMembers: groupMembers, sessionMembers: sessionMembers,
                clock: { Date(timeIntervalSince1970: time) }
            )
        }

        func entries() -> [[String: Any]]? {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object["entries"] as? [[String: Any]]
        }
    }

    private static func member(_ pid: pid_t, _ sec: Int, _ usec: Int = 0) -> ProcessGroupLedger.Member {
        ProcessGroupLedger.Member(pid: pid, start: .init(sec: sec, usec: usec))
    }

    /// Records every signal and answers like a live process.
    private final class Signals: Sendable {
        let calls = Mutex<[[Int32]]>([])
        func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
            calls.withLock { $0.append([pid, signal]) }
            return 0
        }
        var all: [[Int32]] { calls.withLock { $0 } }
    }

    @Test func aLeaderlessGroupIsReapedByTheMembersThatWereAlreadyRunningWhenItWasLastSeenAlive() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        rig.ledger(at: 2000).record([500])
        let signals = Signals()
        let killed = rig.ledger(
            startTime: { _ in nil },
            groupMembers: { $0 == 500 ? [Self.member(601, 1999), Self.member(602, 2001), Self.member(603, 2000)] : [] }
        ).reapOrphans(signal: signals.send)
        // Each member alone, never the group: 602 started after the group was last seen alive, so it may be a stranger.
        #expect(signals.all == [[601, SIGKILL], [603, SIGKILL]])
        #expect(killed == [500])
        #expect(rig.entries()?.isEmpty == true)
    }

    @Test func aLeaderlessGroupWithOnlyNewerMembersKillsNothing() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        rig.ledger(at: 2000).record([500])
        let signals = Signals()
        let killed = rig.ledger(startTime: { _ in nil }, groupMembers: { _ in [Self.member(602, 2001)] }).reapOrphans(signal: signals.send)
        #expect(signals.all.isEmpty)
        #expect(killed.isEmpty)
    }

    @Test func anEntryWithoutAliveAtIsNeverSweptByMemberOrByTerminal() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try Data(#"{"bootTime":1000,"entries":[{"pgid":500,"startSec":1000,"startUsec":5,"tty":77}]}"#.utf8).write(to: rig.file)
        let signals = Signals()
        let killed = rig.ledger(
            startTime: { _ in nil }, groupMembers: { _ in [Self.member(601, 1)] }, sessionMembers: { _ in [Self.member(701, 1)] }
        ).reapOrphans(signal: signals.send)
        #expect(signals.all.isEmpty)
        #expect(killed.isEmpty)
    }

    @Test func aDifferentLiveProcessWithTheGroupIDIsNotTouchedOrSwept() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        rig.ledger(at: 2000).record([500])
        let signals = Signals()
        let killed = rig.ledger(
            startTime: { _ in (3000, 0) }, groupMembers: { _ in [Self.member(601, 1)] }
        ).reapOrphans(signal: signals.send)
        #expect(signals.all.isEmpty)
        #expect(killed.isEmpty)
    }

    @Test func aTerminalsSessionIsSweptForOlderProcessesAfterTheGroupIsKilled() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        rig.ledger(at: 2000).record([500], ttys: [500: 77])
        let seen = Mutex<[pid_t]>([])
        let signals = Signals()
        let killed = rig.ledger(sessionMembers: { session in
            seen.withLock { $0.append(session) }
            return [Self.member(701, 1500), Self.member(702, 2500)]
        }).reapOrphans(signal: signals.send)
        // The shell's session: its id is the shell's pid, the group id.
        #expect(seen.withLock { $0 } == [500])
        #expect(signals.all == [[-500, 0], [-500, SIGKILL], [701, SIGKILL]])
        #expect(killed == [500])
    }

    @Test func aTerminalSweepAlsoRunsWhenTheLeaderIsGone() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        rig.ledger(at: 2000).record([500], ttys: [500: 77])
        let signals = Signals()
        let killed = rig.ledger(startTime: { _ in nil }, sessionMembers: { _ in [Self.member(701, 1500)] }).reapOrphans(signal: signals.send)
        #expect(signals.all == [[701, SIGKILL]])
        // No group was killed, only a job-control child.
        #expect(killed.isEmpty)
    }

    @Test func neverKillsItselfOrItsParentWhateverTheListingSays() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        rig.ledger(at: 2000).record([500], ttys: [500: 77])
        let signals = Signals()
        _ = rig.ledger(
            startTime: { _ in nil },
            groupMembers: { _ in [Self.member(getpid(), 1), Self.member(getppid(), 1), Self.member(1, 1)] },
            sessionMembers: { _ in [Self.member(getpid(), 1), Self.member(getppid(), 1)] }
        ).reapOrphans(signal: signals.send)
        #expect(signals.all.isEmpty)
    }

    @Test func aRegistryHeartbeatStampsLiveGroupsAndDropsEmptyOnes() {
        let rig = try! Rig()
        defer { rig.temp.remove() }
        let clock = Mutex(Date(timeIntervalSince1970: 100))
        let registry = ProcessGroupRegistry(now: { clock.withLock { $0 } })
        registry.observe(ProcessGroupLedger(url: rig.file, bootTime: { 1000 }, startTime: { _ in (1, 0) }, clock: { clock.withLock { $0 } }))
        registry.register(500, tty: 77)
        registry.register(501)
        func aliveAt(_ group: Int) -> Double? {
            rig.entries()?.first { ($0["pgid"] as? Int) == group }?["aliveAt"] as? Double
        }
        #expect(aliveAt(500) == 100 && aliveAt(501) == 100)

        clock.withLock { $0 = Date(timeIntervalSince1970: 200) }
        registry.heartbeat { $0 == 501 }
        #expect(registry.live == [500])
        #expect(aliveAt(500) == 200)
        #expect(aliveAt(501) == nil)
        #expect(rig.entries()?.first?["tty"] as? Int == 77)

        // Without a ledger it does nothing at all.
        let bare = ProcessGroupRegistry()
        bare.register(600)
        bare.heartbeat { _ in true }
        #expect(bare.live == [600])
    }

    // MARK: Real processes

    @Test(.timeLimit(.minutes(1)))
    func aSurvivorOfADeadLeaderIsKilledByTheNextDaemon() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = ProcessGroupRegistry()
        let real = ProcessGroupLedger(url: rig.file)
        registry.observe(real)
        // The leader waits on stdin; its child sleeps in the same group and survives the leader being killed.
        let process = try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "sleep 60 </dev/null >/dev/null 2>&1 & echo $!; read x"],
            environment: ["PATH": "/usr/bin:/bin"], currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
        var lines = process.output.makeAsyncIterator()
        guard case let .line(data)? = await lines.next(), let member = pid_t(String(decoding: data, as: UTF8.self)) else {
            Issue.record("expected the child's pid")
            return
        }
        // The child exists now, so a heartbeat records the group as seen alive after it started.
        try await Task.sleep(for: .milliseconds(1100))
        registry.heartbeat()

        kill(process.pid, SIGKILL)
        _ = await process.waitForExit()
        #expect(kill(member, 0) == 0, "the member outlives its leader")

        // The next daemon, in a new process, reads the file left behind.
        let killed = ProcessGroupLedger(url: rig.file).reapOrphans()
        #expect(killed == [process.pid])
        #expect(await TerminalProbe.eventually { kill(member, 0) != 0 && errno == ESRCH })
    }

    @Test(.timeLimit(.minutes(1)))
    func aBackgroundJobOfADeadTerminalShellIsKilledByTheNextDaemon() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = ProcessGroupRegistry()
        registry.observe(ProcessGroupLedger(url: rig.file))
        let probe = TerminalProbe()
        // An interactive shell on its controlling terminal: its background job gets a process group of its own, so the
        // shell's group doesn't hold it.
        let process = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PTYProcess, any Error>) in
            Thread.detachNewThread {
                continuation.resume(with: Result {
                    try PTYProcess.launch(
                        PTYConfiguration(
                            executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-f", "-i"],
                            environment: ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path, "TERM": "xterm"],
                            currentDirectory: rig.temp.url, size: PTYSize(cols: 80, rows: 24)
                        ),
                        registry: registry, onOutput: probe.sink
                    )
                })
            }
        }
        #expect(process.send(Data("unsetopt banghist\nsleep 61 & print JOB:$!:END\n".utf8)))
        // `waitFor` matched the echo of the command; the shell's own output follows once it has run it.
        _ = await TerminalProbe.eventually { Self.jobPID(in: probe) != nil }
        let job = Self.jobPID(in: probe)
        let pid = try #require(job)
        #expect(kill(pid, 0) == 0)
        #expect(getpgid(pid) == pid, "job control gives the job its own group")
        #expect(getsid(pid) == process.pid)
        try await Task.sleep(for: .milliseconds(1100))
        registry.heartbeat()
        // The daemon "crashes" here: the file keeps the shell's entry. (A live registry would drop it once the shell's
        // group empties, as the job isn't in it.)
        registry.observe(nil)

        kill(process.pid, SIGKILL)
        _ = await process.waitForExit()
        #expect(kill(pid, 0) == 0, "the job outlives its shell")
        // Out of reach by group (its own) and by terminal (the dead leader took the controlling terminal with it); its
        // session is all that is left.
        #expect(await TerminalProbe.eventually {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.e_tdev == UInt32(bitPattern: -1)
        })
        #expect(getsid(pid) == process.pid)

        _ = ProcessGroupLedger(url: rig.file).reapOrphans()
        #expect(await TerminalProbe.eventually { kill(pid, 0) != 0 && errno == ESRCH })
    }

    /// The pid after `JOB:` in the output so far. The probe consumes text as it matches, so this reads a copy it kept.
    private static func jobPID(in probe: TerminalProbe) -> pid_t? {
        probe.transcript.split(whereSeparator: \.isNewline).lazy.compactMap { line -> pid_t? in
            guard let range = line.range(of: "JOB:"), let end = line.range(of: ":END") else { return nil }
            return pid_t(line[range.upperBound ..< end.lowerBound])
        }.first
    }
}
