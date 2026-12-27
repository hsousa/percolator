import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Sessions gone for good: a committed archive's one, or every session of a removed project.
struct AbandonedSimulators: Sendable {
    let project: Project
    let sessions: [Session]
    /// The project's folder is nobody's either.
    let projectRemoved: Bool
}

/// What abandoned sessions let go of (#1330, ADR 0044): their pins and holds, then their checkouts' booted private
/// devices nobody else uses, through `OwnedSimulatorShutdown`. Devices stay registered. One it can't take down now is
/// left to the idle shutdown.
actor SimulatorAbandonment {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    struct Parts: Sendable {
        let pins: SimulatorPins
        let service: SimulatorService
        let ownership: SimulatorOwnership
        let store: StateStore
        let shutdown: OwnedSimulatorShutdown
        /// Held off these devices meanwhile: letting go makes one idle, and a pending reboot would boot it again.
        let reboots: SimulatorServicesReboot
        /// The booted inventory looks again (a pin went).
        let changed: @Sendable () async -> Void
    }

    private let parts: Parts
    private var running: [UUID: Task<Void, Never>] = [:]
    private var stopped = false

    init(parts: Parts) { self.parts = parts }

    /// Starts letting go and returns: an archive or removal never waits on `xcslot` or `simctl`.
    func abandon(_ gone: AbandonedSimulators) {
        guard !stopped else { return }
        let id = UUID()
        running[id] = Task {
            await release(gone)
            running[id] = nil
        }
    }

    /// Returns once no release is under way (tests).
    func settled() async {
        while let task = running.values.first { await task.value }
    }

    /// Waits for the releases under way; none starts after.
    func stop() async {
        stopped = true
        for task in Array(running.values) { await task.value }
    }

    private func release(_ gone: AbandonedSimulators) async {
        let own = await ownDevices(of: gone)
        let udids = Set(own.map(\.sim.udid))
        // Before letting go of anything.
        await parts.reboots.suspend(udids)
        for session in gone.sessions {
            // Unarchived while the registry was read: what it holds now is its own again.
            if let current = await parts.store.session(session.id), current.status != .archived { continue }
            await parts.pins.release(session: session.id)
            await parts.service.releaseHolds(session: session.id)
        }
        await parts.changed()
        await shutDown(own, abandonedBy: Set(gone.sessions.map(\.id)))
        await parts.reboots.resume(udids)
    }

    private struct Device {
        let sim: SlotsSimList.Sim
        let worktree: String
    }

    /// The private, unleased devices of the checkouts left behind.
    private func ownDevices(of gone: AbandonedSimulators) async -> [Device] {
        // Off the cooperative pool: canonical paths.
        let checkouts = await BlockingIO.runToCompletion {
            var paths = Set(gone.sessions.map { CheckoutEnvironment.checkout(session: $0, project: gone.project).worktree })
            if gone.projectRemoved { paths.insert(URL(fileURLWithPath: gone.project.path, isDirectory: true).canonicalized.path) }
            return paths
        }
        var own: [Device] = []
        for worktree in checkouts.sorted() where await !isShared(worktree) {
            own += await parts.ownership.entries(of: worktree).values
                .filter { SimulatorExpiry.isPrivate($0.name) && $0.leased == false }
                .sorted { $0.udid < $1.udid }
                .map { Device(sim: $0, worktree: worktree) }
        }
        return own
    }

    private func shutDown(_ own: [Device], abandonedBy sessions: Set<SessionID>) async {
        guard !own.isEmpty else { return }
        let booted: Set<String>
        do { booted = try await parts.service.bootedUDIDs() } catch {
            Self.logger.error("abandoned: simulator list failed: \(String(describing: error), privacy: .public)")
            return
        }
        for device in own {
            let udid = device.sim.udid.uppercased()
            // A daemon stopping waits for the device under way only.
            guard !stopped else { return }
            // Asked per device, after the awaits: a new session may have taken the checkout (a pool slot) meanwhile.
            guard booted.contains(udid), await !isShared(device.worktree) else { continue }
            // The pin last: one placed meanwhile keeps the device.
            // An abandoned session's own doesn't: one placed while it was going is about to be taken back (`SimulatorKeeper`).
            guard await !parts.pins.isPinned(udid, ignoring: sessions) else { continue }
            // A tab, hold, lease or another daemon's use refuses it.
            let outcome = await parts.shutdown(udid: udid, registered: device.sim.udid)
            Self.logger.info("abandoned: simulator \(udid, privacy: .public): \(String(describing: outcome), privacy: .public)")
        }
    }

    /// Whether an unarchived session works in `worktree`; a project's unused workspace doesn't.
    private func isShared(_ worktree: String) async -> Bool {
        let snapshot = await parts.store.snapshot
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return await BlockingIO.runToCompletion {
            snapshot.sessions.contains { session in
                guard session.status != .archived, let project = projects[session.projectID], !project.isUnusedWorkspace(session) else { return false }
                return CheckoutEnvironment.checkout(session: session, project: project).worktree == worktree
            }
        }
    }
}
