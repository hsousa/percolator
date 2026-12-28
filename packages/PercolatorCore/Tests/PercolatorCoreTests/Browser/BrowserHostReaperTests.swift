import Darwin
import Foundation
import Testing

@testable import PercolatorCore

/// The browser host a previous daemon left running (#319): recorded at spawn, reaped at the next start. Never the wrong
/// process: reused pid (start time), not a group leader, ourselves/parent/pid 0-1, a linked or oversize record file.
@Suite(.timeLimit(.minutes(1)))
struct BrowserHostReaperTests {
    typealias Rig = UnixSocketHostLauncherTests.Rig
    typealias Record = BrowserHostReaper.Record

    static func write(_ record: Record, to file: URL) throws {
        try JSONEncoder().encode(record).write(to: file)
    }

    static func exists(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0
    }

    @Test func aRecordedLiveHostIsReapedAndTheFileRemoved() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        BrowserHostReaper.record(pid: process.pid, to: file)
        #expect(BrowserHostReaper.runningHost(pidFile: file) == process.pid)
        let start = try #require(ProcessGroupLedger.processStartTime(pid))
        #expect(try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
            == Record(pid: pid, startSec: start.sec, startUsec: start.usec))
        var info = stat()
        #expect(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(await BrowserHostReaper.reap(pidFile: file, grace: .seconds(2)) == pid)
        #expect(BrowserHostReaper.runningHost(pidFile: file) == nil)
        #expect(await UnixSocketHostLauncherTests.gone(pid))
        #expect(!Self.exists(file))
    }

    /// A host ignoring SIGTERM is SIGKILLed after the grace, not before: the grace runs on the manual clock and the host
    /// has its trap installed before the TERM (#772: a TERM before the trap killed it at once).
    @Test func aHostIgnoringTermIsKilledAfterTheGrace() async throws {
        let rig = try Rig.ignoringTerm()
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        BrowserHostReaper.record(pid: process.pid, to: file)
        let clock = ManualClock()
        let grace: Duration = .seconds(5)
        let reap = Task { await BrowserHostReaper.reap(pidFile: file, grace: grace, clock: clock) }
        // One poll short of the grace: still waiting, the host still there.
        await clock.waitForSleepers(1)
        clock.advance(by: grace - BrowserHostReaper.pollInterval)
        await clock.waitForSleepers(1)
        #expect(process.termination == nil, "not killed before the grace ended")
        clock.advance(by: BrowserHostReaper.pollInterval)
        #expect(await untilCancelled(reap) == pid)
        #expect(await untilCancelled { await process.waitForExit() } == .signaled(SIGKILL))
        #expect(!Self.exists(file))
    }

    /// SIGTERM reaches the host alone (a TERMed network service stalls the host's cookie flush); a helper still in its
    /// group once the host is gone is SIGKILLed then, without waiting out the grace.
    @Test func termGoesToTheHostAloneThenStragglersAreKilled() async throws {
        let helper = #"sh -c 'trap "touch \"$0/helper-term\"" TERM; echo $$ > "$0/helper"; while :; do sleep 0.05; done' "$OUT" &"#
        let rig = try Rig(body: helper + "\nwhile [ ! -f \"$OUT/go\" ]; do sleep 0.05; done")
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        #expect(await UnixSocketHostLauncherTests.eventually { rig.text("helper").flatMap { pid_t($0) } != nil })
        let helperPID = try #require(rig.text("helper").flatMap { pid_t($0) })
        defer { if getpgid(helperPID) == pid { kill(helperPID, SIGKILL) } }
        #expect(getpgid(helperPID) == pid, "the helper is in the host's group")
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        BrowserHostReaper.record(pid: process.pid, to: file)
        // A grace beyond the time limit: waiting it out fails the test there, so no wall-clock bound (#472).
        #expect(await BrowserHostReaper.reap(pidFile: file, grace: TestTiming.beyondTheTimeLimit) == pid)
        #expect(await UnixSocketHostLauncherTests.gone(pid))
        #expect(await UnixSocketHostLauncherTests.gone(helperPID))
        #expect(!Self.exists(rig.out.appending(path: "helper-term")), "the helper never saw SIGTERM")
        #expect(!Self.exists(file))
    }

    /// A cancelled reap stops waiting (no spinning until the grace ends) and goes straight to SIGKILL.
    @Test func aCancelledReapKillsAtOnce() async throws {
        let rig = try Rig.ignoringTerm()
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        BrowserHostReaper.record(pid: process.pid, to: file)
        // A clock that never advances: only the cancel can end the wait (#472), and it is sleeping when cancelled.
        let clock = ManualClock()
        let reap = Task { await BrowserHostReaper.reap(pidFile: file, grace: .seconds(5), clock: clock) }
        await clock.waitForSleepers(1)
        #expect(process.termination == nil)
        reap.cancel()
        #expect(await untilCancelled(reap) == pid)
        #expect(await untilCancelled { await process.waitForExit() } == .signaled(SIGKILL))
        #expect(!Self.exists(file))
    }

    /// A reused pid (another start time, to the second or the microsecond) is never signalled.
    @Test func aRecordWithAnotherStartTimeLeavesTheProcessAlone() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        let start = try #require(ProcessGroupLedger.processStartTime(pid))
        for stale in [Record(pid: pid, startSec: start.sec - 1, startUsec: start.usec),
                      Record(pid: pid, startSec: start.sec, startUsec: (start.usec + 1) % 1_000_000)] {
            try Self.write(stale, to: file)
            #expect(await BrowserHostReaper.reap(pidFile: file, grace: .seconds(1)) == nil)
            #expect(UnixSocketHostLauncherTests.alive(pid))
            #expect(!Self.exists(file))
        }
        _ = await process.terminate(grace: .seconds(1))
    }

    /// A host that already exited (pid gone) reaps nothing; the file goes.
    @Test func aHostAlreadyGoneReapsNothing() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        BrowserHostReaper.record(pid: process.pid, to: file)
        _ = await process.terminate(grace: .seconds(1))
        #expect(await UnixSocketHostLauncherTests.gone(pid))
        #expect(await BrowserHostReaper.reap(pidFile: file) == nil)
        #expect(!Self.exists(file))
        // Recording a pid already gone writes nothing.
        BrowserHostReaper.record(pid: pid, to: file)
        #expect(!Self.exists(file))
    }

    @Test func aMissingOrGarbageFileReapsNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: BrowserHostReaper.fileName)
        #expect(await BrowserHostReaper.reap(pidFile: file) == nil)
        for garbage in ["not json", "", "{}", #"{"pid":"12","startSec":1,"startUsec":2}"#, #"{"pid":99999999999,"startSec":1,"startUsec":2}"#] {
            try Data(garbage.utf8).write(to: file)
            #expect(await BrowserHostReaper.reap(pidFile: file) == nil, Comment(rawValue: garbage))
            #expect(!Self.exists(file))
        }
        // A directory in its place: nothing reaped.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(await BrowserHostReaper.reap(pidFile: file) == nil)
    }

    /// Never ourselves, our parent, pid 0/1 or a negative pid (a group signal to -pid), whatever the file says.
    @Test func neverOurselvesOurParentOrSpecialPids() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: BrowserHostReaper.fileName)
        for pid in [getpid(), getppid(), getpgrp(), 0, 1, -1, -getpgrp()] {
            let start = ProcessGroupLedger.processStartTime(pid) ?? (sec: 0, usec: 0)
            try Self.write(Record(pid: pid, startSec: start.sec, startUsec: start.usec), to: file)
            #expect(await BrowserHostReaper.reap(pidFile: file, grace: .milliseconds(100)) == nil, "pid \(pid)")
            #expect(!Self.exists(file))
        }
    }

    /// A live process of ours with the right start time that does not lead its own group (so not a `ManagedProcess`
    /// host; here a child in the test's group) is left alone: a group signal would reach the test runner.
    @Test func aProcessNotLeadingItsGroupIsLeftAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let pid = try TestSpawn.spawn(["/bin/sleep", "30"])
        // Killed on every path (only while unreaped: a reaped pid may be reused); reaped below, not by a blocking
        // `waitpid` in a defer, which the time limit can't end (#469).
        var killed = false
        defer { if !killed { kill(pid, SIGKILL) } }
        #expect(getpgid(pid) == getpgrp())
        let start = try #require(ProcessGroupLedger.processStartTime(pid))
        let file = temp.url.appending(path: BrowserHostReaper.fileName)
        try Self.write(Record(pid: pid, startSec: start.sec, startUsec: start.usec), to: file)
        #expect(await BrowserHostReaper.reap(pidFile: file, grace: .milliseconds(100)) == nil)
        #expect(UnixSocketHostLauncherTests.alive(pid))
        #expect(!Self.exists(file))
        kill(pid, SIGKILL)
        killed = true
        let status = await reapChild(pid)
        #expect(status.map { Termination(waitStatus: $0) } == .signaled(SIGKILL))
    }

    /// A symlink in the record's place is not followed (the link goes, its target stays), nor is an oversize file read.
    @Test func aLinkedOrOversizeRecordIsRefused() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let process = try rig.process()
        let pid = try #require(await rig.pid())
        let target = rig.temp.url.appending(path: "elsewhere.pid")
        BrowserHostReaper.record(pid: process.pid, to: target)
        let file = rig.temp.url.appending(path: BrowserHostReaper.fileName)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(await BrowserHostReaper.reap(pidFile: file, grace: .seconds(1)) == nil)
        #expect(UnixSocketHostLauncherTests.alive(pid))
        #expect(!Self.exists(file))
        #expect(Self.exists(target))
        var padded = try Data(contentsOf: target)
        padded.append(Data(repeating: 0x20, count: BrowserHostReaper.maxFileBytes))
        try padded.write(to: file)
        #expect(await BrowserHostReaper.reap(pidFile: file, grace: .seconds(1)) == nil)
        #expect(UnixSocketHostLauncherTests.alive(pid))
        #expect(!Self.exists(file))
        _ = await process.terminate(grace: .seconds(1))
    }

    /// The launcher records every host it spawns (0600, next to the socket).
    @Test func theLauncherRecordsTheHostItSpawned() async throws {
        let rig = try Rig()
        try await UnixSocketHostLauncherTests.withHost(rig) { _ in
            let pid = try #require(await rig.pid())
            let file = rig.launcher().pidFileURL
            #expect(file == rig.runDirectory.appending(path: BrowserHostReaper.fileName))
            #expect(try JSONDecoder().decode(Record.self, from: Data(contentsOf: file)).pid == pid)
            var info = stat()
            #expect(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        }
    }
}
