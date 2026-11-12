import Darwin

/// A process as its audit token names it (#515, ADR 0007): pid plus pidversion, which the kernel changes on every exec,
/// so an exec'd signed binary is never the process that connected before the exec. Compared for equality only: the
/// socket peer read at accept against the XPC sender of a ticket request. Never a signature check (ADR 0005).
struct PersonPeer: Hashable, Sendable {
    var pid: Int32
    var pidVersion: Int32

    /// `audit_token_to_pid` / `audit_token_to_pidversion` (libbsm) without linking libbsm: words 5 and 7.
    init(token: audit_token_t) {
        pid = Int32(bitPattern: token.val.5)
        pidVersion = Int32(bitPattern: token.val.7)
    }

    init(pid: Int32, pidVersion: Int32) {
        self.pid = pid
        self.pidVersion = pidVersion
    }

    /// The process on the other end of the connected Unix socket `fd` (`LOCAL_PEERTOKEN`), read at accept; nil when the
    /// kernel won't say.
    static func of(socket fd: Int32) -> PersonPeer? {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0, length == socklen_t(MemoryLayout<audit_token_t>.size) else {
            return nil
        }
        let peer = PersonPeer(token: token)
        return peer.pid > 0 ? peer : nil
    }

    /// This process (`TASK_AUDIT_TOKEN`).
    static var current: PersonPeer? {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
        }
        return result == KERN_SUCCESS ? PersonPeer(token: token) : nil
    }
}
