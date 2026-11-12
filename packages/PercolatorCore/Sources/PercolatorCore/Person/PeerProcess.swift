import Darwin
import Foundation

/// The process on the far end of a local connection (#500): the pid that called `connect` (`LOCAL_PEERPID`, read at
/// accept) and its start time, so a pid the kernel later hands to another process is never mistaken for it.
struct PeerProcess: Equatable, Sendable {
    var pid: Int32
    /// Microseconds (`HostPeer.startTime`); nil when the process was already gone at accept.
    var startTime: UInt64?
    /// The peer's pid + pidversion at accept (`LOCAL_PEERTOKEN`, #515): what a person ticket's XPC sender must equal. Nil
    /// when the kernel won't say or names another pid than `LOCAL_PEERPID` (no ticket then).
    var identity: PersonPeer?

    init(pid: Int32, startTime: UInt64?, identity: PersonPeer? = nil) {
        self.pid = pid
        self.startTime = startTime
        self.identity = identity
    }

    /// The peer of the connected Unix socket `fd`, or nil when the kernel won't say.
    static func of(socket fd: Int32) -> PeerProcess? {
        guard let pid = HostPeer.peerPID(fd) else { return nil }
        let identity = PersonPeer.of(socket: fd).flatMap { $0.pid == pid ? $0 : nil }
        return PeerProcess(pid: pid, startTime: HostPeer.startTime(of: pid), identity: identity)
    }

    /// The pid still names the process that connected.
    var isCurrent: Bool {
        guard let startTime else { return false }
        return HostPeer.startTime(of: pid) == startTime
    }

    /// `pid`'s executable name (`proc_pidpath`'s last component, else `proc_name`) and controlling terminal, or nil when
    /// no such process.
    static func program(of pid: Int32) -> PersonOrigin.Program? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var name = ""
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            name = URL(fileURLWithPath: Self.string(buffer)).lastPathComponent
        } else if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
            name = Self.string(buffer)
        }
        return PersonOrigin.Program(name: name, tty: tty(info))
    }

    private static func string(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The controlling terminal's device name (`ttys003`), or nil without one.
    private static func tty(_ info: proc_bsdinfo) -> String? {
        guard info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0, info.e_tdev != UInt32.max else { return nil }
        guard let name = devname(dev_t(bitPattern: info.e_tdev), S_IFCHR) else { return nil }
        let tty = String(cString: name)
        return tty.isEmpty || tty == "??" ? nil : tty
    }
}
