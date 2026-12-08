import Foundation
import PercolatorProtocol

extension Daemon {
    /// What the booted inventory is made of (`makeBootedSimulators`); the process source and clock are test seams.
    struct BootedSimulatorParts {
        var simctl: any SimctlRunning
        var registry: any SimulatorRegistry
        var service: SimulatorService
        var uses: SimulatorUses
        var store: StateStore
        var slots: SlotMonitor
        var states: SimulatorStateHub
    }

    /// The booted inventory (#1304): feeds the build queue snapshot, and looks again after every change the simulator
    /// service reports (boot, shutdown, ensure, holds), which the state hub still hears.
    static func makeBootedSimulators(_ parts: BootedSimulatorParts) async -> BootedSimulators {
        let (service, uses, store, slots) = (parts.service, parts.uses, parts.store, parts.slots)
        let booted = BootedSimulators(
            simctl: parts.simctl, registry: parts.registry,
            context: BootedSimulators.Context(
                holds: { [weak service] in await service?.holdKinds() ?? [:] },
                usedByAnotherDaemon: { await uses.isUsedByAnother(udid: $0) },
                sessions: {
                    let snapshot = await store.snapshot
                    return (snapshot.sessions, snapshot.projects)
                }),
            publish: { await slots.setSimulators($0) })
        let states = parts.states
        await service.setOnChange { [weak states, weak booted] in
            // Off the caller: a boot or control answer never waits on `simctl list`.
            if let states { Task { await states.nudge() } }
            if let booted { Task { await booted.nudge() } }
        }
        return booted
    }

    /// `xcslot sim` through the bundled binary; with a scripted `simctl` xcslot never reaches a real device
    /// (`XcslotHome.simRegistry`).
    static func makeSimRegistry(
        binary: URL?, environment: @escaping @Sendable () async -> [String: String], scripted: Bool
    ) -> any SimulatorRegistry {
        XcslotSimRegistry(binary: binary, environment: {
            XcslotHome.simRegistry(environment: await environment(), scriptedSimctl: scripted)
        })
    }
}
