import Darwin
import Foundation
import Synchronization

/// Who holds or waits for a device lease (holder: the lock file's contents; waiter: its wait record).
public struct DeviceClaim: Codable, Sendable, Equatable {
    public var udid: String
    public var pid: Int32
    public var label: String
    public var project: String
    public var worktree: String
    /// Holder: when it acquired; waiter: when it started waiting.
    public var since: Date
    /// A waiter that already holds a pool slot (nested run). A top-level holder waiting for a slot yields its lease to
    /// it (`slotHoldingWaiter`), else the two deadlock: slot -> device vs device -> slot. Optional (older records).
    public var holdsSlot: Bool?

    public init(udid: String, pid: Int32, label: String, project: String, worktree: String, since: Date, holdsSlot: Bool? = nil) {
        self.udid = udid
        self.pid = pid
        self.label = label
        self.project = project
        self.worktree = worktree
        self.since = since
        self.holdsSlot = holdsSlot
    }
}

/// One leased or awaited device in a snapshot.
public struct DeviceStatus: Codable, Sendable, Equatable {
    public var udid: String
    public var holder: DeviceClaim?
    /// Oldest first.
    public var waiting: [DeviceClaim]

    public init(udid: String, holder: DeviceClaim?, waiting: [DeviceClaim]) {
        self.udid = udid
        self.holder = holder
        self.waiting = waiting
    }
}

/// Held device leases: one `flock(LOCK_EX)` fd per device (`O_CLOEXEC`; the kernel drops them if we die). `release()`
/// (or deinit) closes them; lock files stay (unlinking a flock file races its next opener).
public final class DeviceLease: Sendable {
    public let udids: [String]
    private let fds: Mutex<[Int32]>

    init(udids: [String], fds: [Int32]) {
        self.udids = udids
        self.fds = Mutex(fds)
    }

    deinit { release() }

    public func release() {
        let all = fds.withLock { fds in
            defer { fds = [] }
            return fds
        }
        all.forEach(FileLock.close)
    }
}

public enum DeviceAcquisition: Sendable {
    case acquired(DeviceLease)
    /// The deadline passed while `udid` was busy; every device acquired before it was released.
    case gaveUp(udid: String, holder: DeviceClaim?)
}

/// Exclusive per-device leases (#487): `<root>/devices/<UDID>.lock` (flock = lease, contents = holder's `DeviceClaim`),
/// `<root>/devices/waits/<UDID>.<pid>.<uuid>.json` (a waiter's claim, locked by it while it waits).
public struct DeviceStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    var devicesDir: URL { root.appending(path: "devices", directoryHint: .isDirectory) }
    var waitsDir: URL { devicesDir.appending(path: "waits", directoryHint: .isDirectory) }
    func lockPath(_ udid: String) -> String { devicesDir.appending(path: "\(udid).lock").path }

    /// Leases `udids` in the given (sorted) order, polling a busy device every `poll` until `deadline`. `report` gets a
    /// wait line whenever a busy device's holder changes. Throws on lock I/O failure (after releasing what it took).
    /// `claim`'s `udid` is replaced per device. Cancellation throws `CancellationError` (after releasing).
    public func acquire(
        udids: [String], claim: DeviceClaim, deadline: ContinuousClock.Instant, poll: Duration = .milliseconds(250),
        report: (String) -> Void
    ) async throws -> DeviceAcquisition {
        var fds: [Int32] = []
        func releaseAll() { fds.forEach(FileLock.close) }
        do {
            try StoreFiles.createDirectory(devicesDir)
            for udid in udids {
                var mine = claim
                mine.udid = udid
                var wait: WaitRecord?
                defer { wait?.remove() }
                var reported: Int32??
                while true {
                    mine.since = Date()
                    // A slot-holding waiter goes first (a top-level run that just yielded must not grab it straight back).
                    let deferred = claim.holdsSlot != true && (try? slotHoldingWaiter(for: [udid])) == true
                    if !deferred, let fd = try tryAcquire(udid: udid, claim: mine) {
                        fds.append(fd)
                        break
                    }
                    let holder = holder(udid: udid)
                    if wait == nil { wait = try? registerWait(mine) }
                    if reported != .some(holder?.pid) {
                        reported = .some(holder?.pid)
                        report(WaitMessage.deviceWaiting(udid: udid, holder: holder, now: Date()))
                    }
                    let now = ContinuousClock.now
                    guard now < deadline else {
                        releaseAll()
                        return .gaveUp(udid: udid, holder: holder)
                    }
                    try await Task.sleep(until: min(now + poll, deadline))
                }
            }
        } catch {
            releaseAll()
            throw error
        }
        return .acquired(DeviceLease(udids: udids, fds: fds))
    }

    /// The lock fd when `udid` was free (claim written into it), nil when someone else holds it.
    func tryAcquire(udid: String, claim: DeviceClaim) throws -> Int32? {
        let fd = try FileLock.open(lockPath(udid), flags: O_RDWR | O_CREAT)
        do {
            guard try FileLock.tryLock(fd) else {
                FileLock.close(fd)
                return nil
            }
        } catch {
            FileLock.close(fd)
            throw error
        }
        // Cosmetic (who holds it): a failed write leaves the claim unreadable ("unknown"), never the lease.
        if let data = try? StoreCoding.encoder().encode(claim), ftruncate(fd, 0) == 0, lseek(fd, 0, SEEK_SET) == 0 {
            try? FileLock.writeAll(fd, data)
        }
        return fd
    }

    /// The holder's claim as last written; nil when unreadable (a holder between lock and write, or garbage).
    public func holder(udid: String) -> DeviceClaim? {
        StoreFiles.read(URL(fileURLWithPath: lockPath(udid)), limit: StoreFiles.maxTicketBytes)
            .flatMap { try? StoreCoding.decoder().decode(DeviceClaim.self, from: $0) }
    }

    /// A wait record locked for the caller's wait. Under `waits/.lock` (writes and sweeps; a temp file is unlocked between
    /// its create and its flock): dead records (unlocked; open failure -> the name's pid) and temp leftovers are deleted.
    func registerWait(_ claim: DeviceClaim) throws -> WaitRecord {
        try StoreFiles.createDirectory(waitsDir)
        return try FileLock.withLock(at: waitsDir.appending(path: ".lock").path) {
            for (name, pid) in try waitRecordNames() {
                let path = waitsDir.appending(path: name).path
                // UUID names: a dead waiter's name is never reused, so unlinking it can't hit a live record.
                if try !Liveness.flock.isLive(path: path, pid: pid) { _ = Darwin.unlink(path) }
            }
            try StoreFiles.sweepTemps(in: waitsDir)
            let url = waitsDir.appending(path: "\(claim.udid).\(claim.pid).\(UUID().uuidString).json")
            let fd = try StoreFiles.writeLocked(try StoreCoding.encoder().encode(claim), to: url)
            return WaitRecord(url: url, fd: fd)
        }
    }

    /// Whether a live waiter for one of `udids` already holds a pool slot (deadlock avoidance, `DeviceClaim.holdsSlot`).
    public func slotHoldingWaiter(for udids: [String]) throws -> Bool {
        let wanted = Set(udids)
        return try liveWaiters().contains { wanted.contains($0.udid) && $0.holdsSlot == true }
    }

    /// `<UDID>.<pid>.<uuid>.json` names in `waits/` with their pid (0 when unparsable).
    private func waitRecordNames() throws -> [(name: String, pid: Int32)] {
        try StoreFiles.list(waitsDir).filter { $0.hasSuffix(".json") && !$0.hasPrefix(StoreFiles.tempPrefix) }.map { name in
            let parts = name.split(separator: ".")
            return (name, parts.count == 4 ? Int32(parts[1]) ?? 0 : 0)
        }
    }

    private func liveWaiters() throws -> [DeviceClaim] {
        try waitRecordNames().compactMap { name, pid in
            let url = waitsDir.appending(path: name)
            guard try Liveness.flock.isLive(path: url.path, pid: pid) else { return nil }
            return StoreFiles.read(url, limit: StoreFiles.maxTicketBytes).flatMap { try? StoreCoding.decoder().decode(DeviceClaim.self, from: $0) }
        }
    }

    /// Whether `udid`'s lease is held, without taking it: `fcntl(F_GETLK)` sees a `flock`. Creates nothing: no lock file
    /// is not held. nil = unknown (no udid, not a regular file, any error): the caller treats it as held. As
    /// `BuildLock`, never in a process holding a `fcntl` lock on the file.
    public func isHeld(udid: String) -> Bool? {
        guard !udid.isEmpty, !udid.contains("/") else { return nil }
        // O_NONBLOCK: opening a planted FIFO must not block.
        let fd = open(lockPath(udid), O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? false : nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // Asking as a reader: only an exclusive lock conflicts. `l_pid` is -1 for a flock.
        var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_RDLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &lock) == 0 else { return nil }
        return lock.l_type != Int16(F_UNLCK)
    }

    /// Held and awaited devices, by UDID. Read-only: creates nothing; lock files nobody holds are skipped. Probing a
    /// free lock takes it for an instant (an acquirer then retries one poll later): `xcslot status` only, never the daemon.
    public func snapshot() throws -> [DeviceStatus] {
        var statuses: [String: DeviceStatus] = [:]
        for name in try StoreFiles.list(devicesDir) where name.hasSuffix(".lock") && !name.hasPrefix(".") {
            let udid = String(name.dropLast(5))
            guard try Liveness.flock.isLive(path: lockPath(udid), pid: 0) else { continue }
            let holder = holder(udid: udid)
                ?? DeviceClaim(udid: udid, pid: 0, label: "unknown", project: "", worktree: "", since: Date())
            statuses[udid] = DeviceStatus(udid: udid, holder: holder, waiting: [])
        }
        for claim in try liveWaiters() {
            statuses[claim.udid, default: DeviceStatus(udid: claim.udid, holder: nil, waiting: [])].waiting.append(claim)
        }
        return statuses.values
            .map { status in
                var status = status
                status.waiting.sort { $0.since < $1.since }
                return status
            }
            .sorted { $0.udid < $1.udid }
    }
}

/// A waiter's locked record; `remove()` deletes it and drops the lock.
struct WaitRecord {
    let url: URL
    let fd: Int32

    func remove() {
        _ = Darwin.unlink(url.path)
        FileLock.close(fd)
    }
}
