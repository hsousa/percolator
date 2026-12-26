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
        /// Its project config changes move the checkouts' simulator services (#1322).
        var manager: SessionManager
    }

    /// The booted inventory (#1304): feeds the build queue snapshot, and looks again after every change the simulator
    /// service reports (boot, shutdown, ensure, holds), which the state hub still hears. Each look goes through the
    /// eviction (#1305) before it is published: it fills `nextShutdownAt` and trims over the cap. Pins (#1306): the
    /// inventory shows them, the eviction and the idle shutdown respect them, the keeper places them.
    /// What `makeBootedSimulators` builds.
    struct BootedSimulatorPieces {
        var booted: BootedSimulators
        var eviction: SimulatorEviction
        var idle: SimulatorIdleShutdown
        var keeper: SimulatorKeeper
        /// Slimmed services (#1322): the registry push; its reboots follow the inventory.
        var services: SimulatorServicesSync
        /// What an archive or a project removal lets go of (#1330).
        var abandoned: SimulatorAbandonment
    }

    static func makeBootedSimulators(_ parts: BootedSimulatorParts) async -> BootedSimulatorPieces {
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
        let reboots = SimulatorServicesReboot(
            shutdown: OwnedSimulatorShutdown(service: service, registry: parts.registry, uses: uses), registry: parts.registry,
            boot: { [weak service] udid in try await service?.boot(udid: udid) })
        let entitlements = SimulatorEntitlements()
        let mergeQueues = loader.paths.mergeQueueRoot
        let services = SimulatorServicesSync(
            registry: parts.registry, reboots: reboots, clock: parts.clock, entitlements: entitlements,
            checkouts: {
                var all: Set<String> = []
                for project in await store.snapshot.projects { all.formUnion(await checkouts(of: project.id, store: store, mergeQueues: mergeQueues)) }
                // A folder that is gone (moved, unmounted) isn't open: xcslot drops its list, so it is sent again once back.
                let open = all.sorted()
                return await BlockingIO.runToCompletion { open.filter(isFolder) }
            },
            settings: serviceSettings(store: store, loader: loader, entitlements: entitlements))
        await service.setBeforeBoot { [weak services] udid in await services?.prepareBoot(udid: udid) }
        // A session's checkout is there (#1517): before its setup command or first prompt can create a simulator.
        await parts.manager.setCheckoutReady { session, project in
            await services.prepare(worktree: await BlockingIO.runToCompletion {
                CheckoutEnvironment.checkout(session: session, project: project).worktree
            })
        }
        // A project's config files changed: its checkouts' simulators follow (#1322).
        await parts.manager.setSimulatorServicesChanged { id in
            for worktree in await checkouts(of: id, store: store, mergeQueues: mergeQueues) { await services.sync(worktree: worktree) }
        }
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
            warn: { await store.publishNotice(.simulatorHighCPU($0)) },
            publish: { list in
                // A device that went down loses its pin: booted again later, it starts unpinned.
                await pins.retain(booted: Set(list.map { $0.udid.uppercased() }))
                let (list, cap) = await eviction.observe(list)
                await reboots.observe(list)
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
        let abandoned = SimulatorAbandonment(
            parts: SimulatorAbandonment.Parts(
                pins: pins, service: service, ownership: parts.ownership, store: store,
                shutdown: OwnedSimulatorShutdown(service: service, registry: parts.registry, uses: uses),
                reboots: reboots, changed: { await booted.nudge() }))
        await parts.manager.setSimulatorsAbandonedHook { await abandoned.abandon($0) }
        return BootedSimulatorPieces(
            booted: booted, eviction: eviction, idle: idle, keeper: keeper, services: services, abandoned: abandoned)
    }

    /// A checkout's `simulators.services` (#1322) over its entitlements (#1517): its own shared file and the project root's local one (#1608) when it is a git
    /// project's root, its merge queue's worktree or one of its unarchived sessions' checkouts; the global config alone for a non-git project's; nil
    /// (left alone) otherwise, and while its folder is gone.
    static func serviceSettings(
        store: StateStore, loader: ConfigLoader, entitlements: SimulatorEntitlements
    ) -> @Sendable (String, SimulatorEntitlements.Look) async -> SimulatorServiceSettings? {
        let mergeQueues = loader.paths.mergeQueueRoot
        return { worktree, look in
            let snapshot = await store.snapshot
            // Off the cooperative pool: canonical paths and file reads.
            return await BlockingIO.runToCompletion {
                let owner = project(of: worktree, in: snapshot, mergeQueues: mergeQueues)
                guard let owner, isFolder(worktree) else { return nil }
                let checkout = URL(fileURLWithPath: worktree, isDirectory: true)
                return SimulatorServiceSettings(
                    checkout: checkout, of: owner, loader: loader,
                    entitlements: entitlements.found(in: checkout, look: look).turnedOn)
            }
        }
    }

    /// The project whose root, unarchived session or merge queue has `worktree` as its checkout. Blocking.
    private static func project(of worktree: String, in snapshot: Snapshot, mergeQueues: URL) -> Project? {
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return snapshot.projects.first { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path == worktree }
            ?? snapshot.sessions.lazy.filter { $0.status != .archived }.compactMap { session -> Project? in
                guard let project = projects[session.projectID],
                      CheckoutEnvironment.checkout(session: session, project: project).worktree == worktree else { return nil }
                return project
            }.first
            ?? snapshot.projects.first { $0.isGitRepository && MergeQueue.checkouts(in: mergeQueues, of: $0.id).contains(worktree) }
    }

    /// Mutes simulators a test run holds (#1612) and names their sound to the state hub; nil without `audio`.
    static func makeMuter(
        audio: (any SimulatorAudio)?, registry: any SimulatorRegistry, clock: any Clock<Duration>, store: StateStore, loader: ConfigLoader,
        states: SimulatorStateHub
    ) async -> SimulatorMuter? {
        guard let audio else { return nil }
        let muter = SimulatorMuter(
            audio: audio, registry: registry, clock: clock, settings: muteSettings(store: store, loader: loader),
            changed: { [weak states] in Task { await states?.nudge() } })
        await states.setSounds { [weak muter] in await muter?.sounds() ?? [:] }
        return muter
    }

    /// `simulators.muteDuringTests` of each checkout (#1612), read now: its own shared file and the project root's local one,
    /// like its services (`serviceSettings`); the global config alone for a checkout of no project here.
    static func muteSettings(store: StateStore, loader: ConfigLoader) -> @Sendable (Set<String>) async -> [String: Bool] {
        let mergeQueues = loader.paths.mergeQueueRoot
        return { worktrees in
            guard !worktrees.isEmpty else { return [:] }
            let snapshot = await store.snapshot
            return await BlockingIO.runToCompletion {
                worktrees.reduce(into: [:]) { settings, worktree in
                    let owner = project(of: worktree, in: snapshot, mergeQueues: mergeQueues)
                    let layers = if let owner, owner.isGitRepository {
                        loader.readLayers(checkout: URL(fileURLWithPath: worktree, isDirectory: true), projectRoot: URL(fileURLWithPath: owner.path, isDirectory: true))
                    } else {
                        loader.readLayers(repositoryRoot: nil)
                    }
                    settings[worktree] = layers.local?.simulators?.muteDuringTests ?? layers.shared?.simulators?.muteDuringTests
                        ?? layers.global?.simulators?.muteDuringTests ?? ResolvedConfig.defaultSimulatorsMuteDuringTests
                }
            }
        }
    }

    private static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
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
            changed: { await booted.nudge() },
            isLive: { id in
                guard let session = await store.session(id) else { return false }
                return session.status != .archived
            })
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
