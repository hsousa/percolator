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
        /// Global `xcslot.simBootCap` and `simIdleShutdownMinutes`, read per check.
        var loader: ConfigLoader
        /// The idle shutdown's and the eviction's checks.
        var clock: any Clock<Duration>
        /// A session's checkout's devices, for its pins (#1306).
        var ownership: SimulatorOwnership
        /// Each notification it makes pins the session's devices (#1306).
        var notifier: HostNotifier
    }

    /// The booted inventory (#1304): feeds the build queue snapshot, and looks again after every change the simulator
    /// service reports (boot, shutdown, ensure, holds), which the state hub still hears. Each look goes through the
    /// eviction (#1305) before it is published: it fills `nextShutdownAt` and trims over the cap. Pins (#1306): the
    /// inventory shows them, the eviction and the idle shutdown respect them, the keeper places them.
    static func makeBootedSimulators(
        _ parts: BootedSimulatorParts
    ) async -> (BootedSimulators, SimulatorEviction, SimulatorIdleShutdown, SimulatorKeeper) {
        let (service, uses, store, slots, loader) = (parts.service, parts.uses, parts.store, parts.slots, parts.loader)
        let pins = SimulatorPins()
        let idle = makeSimulatorIdle(
            service, uses: uses, store: store, registry: parts.registry, loader: loader, clock: parts.clock, pins: pins)
        let eviction = SimulatorEviction(
            shutdown: OwnedSimulatorShutdown(service: service, registry: parts.registry, uses: uses),
            inputs: SimulatorEviction.Inputs(
                // Off the cooperative pool: a config read per look.
                cap: { await BlockingIO.runToCompletion { loader.load(repositoryRoot: nil).config.xcslot.resolvedSimBootCap() } },
                memoryHeld: { await slots.isHoldingForMemory() }, idleDeadlines: { await idle.deadlines() },
                isPinned: { await pins.active($0) != nil }),
            clock: parts.clock)
        let booted = BootedSimulators(
            simctl: parts.simctl, registry: parts.registry,
            context: BootedSimulators.Context(
                holds: { [weak service] in await service?.holdKinds() ?? [:] },
                usedByAnotherDaemon: { await uses.isUsedByAnother(udid: $0) },
                sessions: {
                    let snapshot = await store.snapshot
                    return (snapshot.sessions, snapshot.projects)
                },
                pins: { await pins.active() }),
            publish: { list in
                // A device that went down loses its pin: booted again later, it starts unpinned.
                await pins.retain(booted: Set(list.map { $0.udid.uppercased() }))
                let (list, cap) = await eviction.observe(list)
                await slots.setSimulators(list, cap: cap > 0 ? cap : nil)
            })
        let states = parts.states
        await service.setOnChange { [weak states, weak booted] in
            // Off the caller: a boot or control answer never waits on `simctl list`.
            if let states { Task { await states.nudge() } }
            if let booted { Task { await booted.nudge() } }
        }
        let keeper = makeSimulatorKeeper(pins: pins, store: store, ownership: parts.ownership, service: service, booted: booted)
        // A notification for a session pins its devices; the notifier must not wait.
        await parts.notifier.observeDelivered { notification in
            Task { await keeper.pinAutomatically(session: notification.sessionID) }
        }
        return (booted, eviction, idle, keeper)
    }

    /// Who a pin covers (#1306): a session's checkout's devices through the registry, booted ones through `simctl`; a
    /// change makes the inventory look again.
    static func makeSimulatorKeeper(
        pins: SimulatorPins, store: StateStore, ownership: SimulatorOwnership, service: SimulatorService, booted: BootedSimulators
    ) -> SimulatorKeeper {
        SimulatorKeeper(
            pins: pins,
            ownedUDIDs: { id in
                guard let session = await store.session(id), session.status != .archived,
                      let project = await store.project(session.projectID) else { return nil }
                return await ownership.udids(of: CheckoutEnvironment.checkout(session: session, project: project).worktree)
            },
            bootedUDIDs: { try await service.bootedUDIDs() },
            changed: { await booted.nudge() })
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
