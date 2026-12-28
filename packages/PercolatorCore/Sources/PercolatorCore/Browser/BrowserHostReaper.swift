import Darwin
import Foundation

/// The browser host a previous daemon left running (#319). `UnixSocketHostLauncher` records each host it spawns in
/// `<run>/browser-host.pid` (pid + start time). At start (`BrowserService.start`, under the daemon's instance lock, so no
/// other daemon of this home owns it) a host still running with that start time is an orphan: SIGTERM to the host alone,
/// then SIGKILL to its process group once the host is gone or after `grace` (or a cancel) if any member remains; the file
/// is removed either way. A listening orphan holds the host's lock and socket, so
/// without this the launcher would end `host already running`. The process-group ledger reaps it too after a crash, but
/// only when its last heartbeat (2 s) listed the group.
///
/// Never the wrong process: the target must match the recorded start time to the microsecond (a reused pid never does),
/// be ours (uid), lead its own process group (every `ManagedProcess` does: the group signal stays inside it), and not be
/// pid 0/1, this process, its parent or its group. The record file must be a regular file of ours (no symlink), ≤ 4 KiB.
enum BrowserHostReaper {
    struct Record: Codable, Equatable {
        var pid: Int32
        var startSec: Int
        var startUsec: Int
    }

    static let fileName = "browser-host.pid"
    static let pollInterval: Duration = .milliseconds(50)
    static let maxFileBytes = 4096

    /// Best effort: a failed write only costs the next start its reap. Nothing is written for a pid already gone.
    static func record(pid: pid_t, to url: URL) {
        guard let start = ProcessGroupLedger.processStartTime(pid),
              let data = try? JSONEncoder().encode(Record(pid: pid, startSec: start.sec, startUsec: start.usec)) else { return }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        chmod(url.path, 0o600)
    }

    /// The pid it signalled, or nil (no file, not a regular file of ours, garbage, gone, reused, not a group leader of
    /// ours, ourselves, our parent or our group).
    @discardableResult
    static func reap(pidFile url: URL, grace: Duration = .seconds(5), clock: any Clock<Duration> = ContinuousClock()) async -> pid_t? {
        defer { try? FileManager.default.removeItem(at: url) }
        guard let record = read(url), isTarget(record) else { return nil }
        // The host alone first (as `UnixSocketHostConnection.terminate`): a TERMed network service stalls its cookie flush.
        kill(record.pid, SIGTERM)
        let waited = clock.stopwatch()
        while waited() < grace, isTarget(record) {
            // Cancelled: straight to the KILL below, no spinning on a sleep that returns at once.
            do { try await clock.sleep(for: pollInterval) } catch { break }
        }
        // The host leads its own group (`ManagedProcess`): its CEF helpers go with it. A group outliving its leader keeps
        // the leader's pid as its id (the pid can't be reused meanwhile), so stragglers are still this host's.
        if isTarget(record) || kill(-record.pid, 0) == 0 { kill(-record.pid, SIGKILL) }
        return record.pid
    }

    /// The recorded host while it runs.
    static func runningHost(pidFile url: URL) -> pid_t? {
        read(url).flatMap { isTarget($0) ? $0.pid : nil }
    }

    private static func read(_ url: URL) -> Record? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size <= maxFileBytes,
              let data = try? Data(contentsOf: url), data.count <= maxFileBytes else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    /// Re-checked before every signal: the same process (start time), still ours, still leading its group.
    private static func isTarget(_ record: Record) -> Bool {
        let pid = record.pid
        guard pid > 1, pid != getpid(), pid != getppid(), pid != getpgrp() else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return Int(info.pbi_start_tvsec) == record.startSec && Int(info.pbi_start_tvusec) == record.startUsec
            && info.pbi_uid == getuid() && info.pbi_pgid == UInt32(bitPattern: pid)
    }
}
