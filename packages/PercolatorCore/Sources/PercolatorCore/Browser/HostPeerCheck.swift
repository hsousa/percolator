import Darwin

/// Whether a connected host socket's far end is the host process the launcher spawned (#483). The run dir is 0700 but
/// any same-uid process can bind (or rename and rebind) the socket path; `getpeereid` only proves the uid, and the first
/// line we send carries the launch token. So every launch and media connection is vetted before a byte goes out.
struct HostPeerCheck: Sendable {
    /// Called once per spawn, right after it, with the host's pid; the result vets each socket connected for that host.
    let forHost: @Sendable (pid_t) -> @Sendable (Int32) -> Bool

    static let notTheHost = BrowserHostError.unavailable("socket peer is not the host")

    /// Production: the listener's pid (`LOCAL_PEERPID`) is the spawned host's, and that pid still names the same process
    /// (start time captured at spawn, so a recycled pid fails). A pid can't be borrowed: the exec-handoff that fools a
    /// `LOCAL_PEERTOKEN` signature check keeps the squatter's own pid.
    static let spawnedHost = HostPeerCheck { pid in
        let startTime = HostPeer.startTime(of: pid)
        return { fd in HostPeer.matches(fd, pid: pid, startTime: startTime) }
    }
}

enum HostPeer {
    /// `pid`'s start time in microseconds (as `BrowserHostReaper`): a process that later gets the same pid starts after
    /// this one was reaped, so never matches. nil when no such process. (The kernel's unique id is private API.)
    static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    /// `fd`'s peer process is `pid` and `pid` is still the process whose start time is `startTime`. Any error = false.
    static func matches(_ fd: Int32, pid: pid_t, startTime: UInt64?) -> Bool {
        guard let startTime, let peer = peerPID(fd), peer == pid else { return false }
        return Self.startTime(of: peer) == startTime
    }

    /// The pid of the process on the other end of the connected Unix socket `fd`.
    private static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, length == socklen_t(MemoryLayout<pid_t>.size), pid > 0 else {
            return nil
        }
        return pid
    }
}
