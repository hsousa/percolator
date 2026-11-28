import Darwin
import Foundation

/// How the store decides a ticket's owner is gone.
public enum Liveness: Sendable {
    /// Production: a ticket is live while some process holds `flock(LOCK_EX)` on it (the kernel drops the lock on
    /// exit or crash, so slots never leak).
    case flock
    /// DEBUG/test mode (daemon UI tests write tickets without holding locks): live while `kill(pid, 0)` does not fail
    /// with `ESRCH`.
    case pidAlive

    /// The CLI's read paths (`status`, `watch`): `XCSLOT_LIVENESS=pid` -> `.pidAlive` (a client whose test tickets hold no
    /// lock, e.g. the daemon's UI tests), else `.flock`.
    public static func cli(environment: [String: String]) -> Liveness {
        environment["XCSLOT_LIVENESS"] == "pid" ? .pidAlive : .flock
    }

    /// Whether the ticket at `path` (owned by `pid`) has a live owner. Under `.flock`, an unlocked probe means stale.
    /// The probe's lock drops when its fd closes, before anyone else can see it. Only `ENOENT` on open means gone; any
    /// other open failure (`EACCES`, `EMFILE`, …) falls back to the owner's pid (from the file name): live unless it no
    /// longer exists. A dead owner can't hold the flock, so this never deletes a live ticket, and an unopenable ticket
    /// no longer holds its slot forever. A `flock` failure other than "held elsewhere" throws.
    func isLive(path: String, pid: Int32) throws -> Bool {
        switch self {
        case .flock:
            let fd: Int32
            do {
                fd = try FileLock.open(path, flags: O_RDONLY)
            } catch SlotError.system(_, let code) where code == ENOENT {
                return false
            } catch {
                return Self.pidExists(pid)
            }
            defer { FileLock.close(fd) }
            return try !FileLock.tryLock(fd)
        case .pidAlive:
            return Self.pidExists(pid)
        }
    }

    /// `kill(pid, 0)` doesn't fail with `ESRCH` (EPERM = exists, owned by someone else). Pid ≤0 never exists.
    private static func pidExists(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno != ESRCH
    }
}
