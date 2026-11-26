import Foundation
import Slots

/// `xcslot status [--json] [--pool P]`: per pool `name used/budget`, then `running|waiting  project/worktree  label
/// weight  age` rows. `xcode` (or the `--pool` pool) is listed even when it has no directory yet.
enum StatusCommand {
    static func run(json: Bool, pool filter: String?, environment: [String: String]) -> Int32 {
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        var snapshot: StoreSnapshot
        do {
            snapshot = try store.snapshot(environment: environment)
        } catch {
            Console.error("xcslot: queue unavailable (\(error.reason))")
            return ExitCode.failure
        }
        let wanted = filter ?? PoolConfig.xcodePool
        if !snapshot.pools.contains(where: { $0.name == wanted }) {
            let empty = StoreSnapshot.Pool(
                name: wanted, budget: store.budget(pool: wanted, environment: environment), running: [], waiting: [],
                memory: MemoryGate.gatingLevel(pool: wanted, environment: environment)
            )
            snapshot.pools.append(empty)
            snapshot.pools.sort { PoolRank.rank($0.name) < PoolRank.rank($1.name) }
        }
        // The header's level: the snapshot's own (one read), unless no gated pool is listed.
        let memory = snapshot.pools.lazy.compactMap(\.memory).first
            ?? MemoryGate.level(pool: PoolConfig.xcodePool, environment: environment)
        if let filter { snapshot.pools.removeAll { $0.name != filter } }
        // Informational: an unreadable `devices/` must not hide the pools.
        snapshot.devices = (try? store.devices.snapshot()) ?? []
        if json {
            do {
                Console.out(try JSONOutput.encode(snapshot))
            } catch {
                Console.error("xcslot: \(error.reason)")
                return ExitCode.failure
            }
            return ExitCode.ok
        }
        Console.out(render(snapshot, now: Date(), memory: memory))
        return ExitCode.ok
    }

    /// `memory` (#685, this process's view: env and the kernel): a first line when the gate holds gated pools' heads.
    static func render(_ snapshot: StoreSnapshot, now: Date, memory: MemoryPressure = .normal) -> String {
        var lines: [String] = []
        if memory != .normal {
            lines.append("memory pressure \(memory.rawValue): \(MemoryGate.gatedPools.joined(separator: ", ")) admit only into an empty pool")
        }
        for pool in snapshot.pools {
            lines.append("\(pool.name) \(pool.used)/\(pool.budget)")
            if let priority = pool.priority {
                lines.append("  priority \(priority.worktree) until \(priority.until.formatted(date: .omitted, time: .shortened))")
            }
            lines += table(pool.running.map { row("running", $0, now: now) } + pool.waiting.map { waiting in
                // Held by its build folder (#815): who holds it, not just the age.
                row("waiting", waiting, now: now) + (pool.folderHold(waiting, now: now).map { [folderText($0, now: now)] }
                    ?? pool.outsideHold(waiting).map { ["folder " + WaitMessage.outsideHolder(pid: $0)] } ?? [])
            })
        }
        // Device leases (#487): `held|waiting  UDID  project/worktree  label  pid N  age`, only when any exist.
        let deviceRows = snapshot.devices.flatMap { status in
            (status.holder.map { [deviceRow("held", $0, now: now)] } ?? []) + status.waiting.map { deviceRow("waiting", $0, now: now) }
        }
        if !deviceRows.isEmpty {
            lines.append("devices")
            lines += table(deviceRows)
        }
        return lines.joined(separator: "\n")
    }

    private static func deviceRow(_ state: String, _ claim: DeviceClaim, now: Date) -> [String] {
        [state, claim.udid, WaitMessage.place(project: claim.project, worktree: claim.worktree), claim.label, "pid \(claim.pid)",
         WaitMessage.age(now.timeIntervalSince(claim.since))]
    }

    /// Indented rows, columns padded to their widest cell (the last column unpadded).
    private static func table(_ rows: [[String]]) -> [String] {
        let columns = rows.map(\.count).max() ?? 0
        let widths = (0..<columns).map { column in rows.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0 }
        return rows.map { row in
            "  " + row.enumerated().map { column, text in
                column == row.count - 1 ? text : text.padding(toLength: widths[column], withPad: " ", startingAt: 0)
            }.joined(separator: "  ")
        }
    }

    /// `folder in use by p/wt "build" 2m [1]` (`next for` a waiter ahead that gets in first).
    static func folderText(_ holder: Ticket, now: Date) -> String {
        "folder " + WaitMessage.folderHolder(holder, now: now)
    }

    private static func row(_ state: String, _ ticket: Ticket, now: Date) -> [String] {
        let since = ticket.admittedAt ?? ticket.enqueuedAt
        var age = WaitMessage.age(now.timeIntervalSince(since))
        if state == "running", let idle = WaitMessage.runningIdle(ticket, now: now) {
            age += " " + idle
        }
        return [state, WaitMessage.place(ticket), ticket.displayLabel, "\(ticket.weight)", age]
    }
}
