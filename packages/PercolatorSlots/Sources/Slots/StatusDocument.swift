import Foundation
import SlotsClient

/// The `api: 1` document for a store snapshot (`xcslot status --json`, `watch --json`): positions and holds come from
/// `StoreSnapshot.Pool` (`Admission.walk`), so xcslot's waits, `status` and every client agree.
public enum StatusDocument {
    /// Waiting jobs keep the snapshot's order; `position` is 1-based in it. A hold: build folder (a running ticket, else a
    /// waiter ahead), else an outside build, else the memory gate, each at `now`.
    public static func make(_ snapshot: StoreSnapshot, now: Date = Date(), includeDevices: Bool = true) -> SlotsStatus {
        let pools = snapshot.pools.map { pool in
            SlotsStatus.Pool(
                name: pool.name, budget: pool.budget, used: pool.used, running: pool.running.map { job($0) },
                waiting: pool.waiting.enumerated().map { index, ticket in
                    job(ticket, position: index + 1, hold: hold(ticket, in: pool, now: now))
                },
                priority: pool.priority.map { SlotsStatus.Priority(worktree: $0.worktree, until: $0.until, exclude: $0.exclude) },
                memory: pool.memory.flatMap { $0 == .normal ? nil : $0.rawValue },
                coresPerBuild: pool.coresPerBuild?.text, cores: pool.coresPerBuild == nil ? nil : PoolConfig.cores()
            )
        }
        let devices = includeDevices ? snapshot.devices.map { status in
            SlotsStatus.Device(udid: status.udid, holder: status.holder.map(claim), waiting: status.waiting.map(claim))
        } : nil
        return SlotsStatus(pools: pools, devices: devices)
    }

    static func hold(_ ticket: Ticket, in pool: StoreSnapshot.Pool, now: Date) -> SlotsStatus.Hold? {
        if let holder = pool.folderHold(ticket, now: now), let folder = ticket.buildFolder { return .folder(folder, holder: holder.seq) }
        if let pid = pool.outsideHold(ticket), let folder = ticket.buildFolder { return .outside(folder, pid: pid) }
        if let level = pool.memoryHold(ticket, now: now) { return .memory(level.rawValue) }
        return nil
    }

    private static func job(_ ticket: Ticket, position: Int? = nil, hold: SlotsStatus.Hold? = nil) -> SlotsStatus.Job {
        SlotsStatus.Job(
            seq: ticket.seq, pid: ticket.pid, pool: ticket.pool, weight: ticket.weight, project: ticket.project,
            worktree: ticket.worktree, label: ticket.label, command: ticket.command, enqueuedAt: ticket.enqueuedAt,
            admittedAt: ticket.admittedAt, lastActivityAt: ticket.lastActivityAt, maxRun: ticket.maxRun, maxIdle: ticket.maxIdle,
            cold: ticket.cold, buildFolder: ticket.buildFolder, position: position, hold: hold
        )
    }

    private static func claim(_ claim: DeviceClaim) -> SlotsStatus.Claim {
        SlotsStatus.Claim(pid: claim.pid, label: claim.label, project: claim.project, worktree: claim.worktree, since: claim.since)
    }
}

extension SlotStore {
    /// `snapshot` with `pool` listed (empty, its budget and gate level) when it has no directory yet: `status` and
    /// `watch --pool` show a named pool either way.
    public func listing(_ pool: String, in snapshot: StoreSnapshot, environment: [String: String]) -> StoreSnapshot {
        guard !snapshot.pools.contains(where: { $0.name == pool }) else { return snapshot }
        var listed = snapshot
        listed.pools.append(StoreSnapshot.Pool(
            name: pool, budget: budget(pool: pool, environment: environment), running: [], waiting: [],
            memory: MemoryGate.gatingLevel(pool: pool, environment: environment),
            coresPerBuild: pool == PoolConfig.xcodePool ? coresPerBuild(environment: environment) : nil
        ))
        listed.pools.sort { PoolRank.rank($0.name) < PoolRank.rank($1.name) }
        return listed
    }
}
