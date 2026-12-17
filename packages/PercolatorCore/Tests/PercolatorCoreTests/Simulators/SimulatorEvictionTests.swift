import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

private let deviceA = "AAAAAAAA-0000-4000-8000-00000000000A"
private let deviceB = "BBBBBBBB-0000-4000-8000-00000000000B"
private let deviceC = "CCCCCCCC-0000-4000-8000-00000000000C"
private let deviceD = "DDDDDDDD-0000-4000-8000-00000000000D"
private let devices = [deviceA, deviceB, deviceC, deviceD]

/// Booted devices that follow every shutdown, xcslot's (`FakeSimRegistry.onShutdown`) or the service's.
private final class EvictSimctl: SimctlRunning, Sendable {
    private let state: Mutex<(booted: Set<String>, shutdowns: [String])>
    let listFails = Mutex(false)

    init(booted: Set<String>) { state = Mutex((booted, [])) }

    var shutdowns: [String] { state.withLock { $0.shutdowns } }
    func isBooted(_ udid: String) -> Bool { state.withLock { $0.booted.contains(udid) } }

    func shutDown(_ udid: String) {
        state.withLock { state in
            state.shutdowns.append(udid)
            state.booted.remove(udid)
        }
    }

    func run(_ arguments: [String]) async throws -> Data {
        if arguments.first == "shutdown" {
            shutDown(arguments[1])
            return Data()
        }
        if listFails.withLock({ $0 }) { throw SimctlError.timedOut }
        let entries = state.withLock { state in
            devices.map { #"{"udid":"\#($0)","name":"n","state":"\#(state.booted.contains($0) ? "Booted" : "Shutdown")"}"# }
        }
        return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entries.joined(separator: ","))]}}"#.utf8)
    }
}

/// `FakeSimRegistry` whose first power-off waits until `open()`: a look can land mid-pass.
private final class GatedRegistry: SimulatorRegistry {
    let inner: FakeSimRegistry
    private let gate = Mutex<(reached: Bool, opened: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, false, nil))

    init(_ inner: FakeSimRegistry) { self.inner = inner }

    var reached: Bool { gate.withLock { $0.reached } }

    func open() {
        let waiter = gate.withLock { state -> CheckedContinuation<Void, Never>? in
            state.opened = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data? {
        if case .expire = request {
            await withCheckedContinuation { continuation in
                let resume = gate.withLock { state -> Bool in
                    state.reached = true
                    guard !state.opened else { return true }
                    state.waiter = continuation
                    return false
                }
                if resume { continuation.resume() }
            }
        }
        return await inner.run(request, environment: extra)
    }
}

/// What a test changes between checks.
private final class Inputs: Sendable {
    let cap = Mutex(2)
    let memory = Mutex(false)
    /// How often the eviction asked whether xcslot holds a build for memory (each ask may run `xcslot status`).
    let memoryAsks = Mutex(0)
    let deadlines = Mutex<[String: Date]>([:])
    /// Pinned now (uppercased udids), as the eviction re-checks right before a shutdown.
    let pinned = Mutex<Set<String>>([])
    let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorEvictionTests {
    private struct Rig {
        let temp: TempDir
        let simctl: EvictSimctl
        let sims: FakeSimRegistry
        let service: SimulatorService
        let uses: SimulatorUses
        let peerUses: SimulatorUses
        let inputs: Inputs
        let eviction: SimulatorEviction
        let usesRoot: URL
        /// The eviction's clock: how long a memory hold has lasted.
        let clock: ManualClock

        var now: Date { inputs.date.withLock { $0 } }
        var store: SimUseStore { SimUseStore(root: usesRoot) }

        /// A booted device as the inventory lists it, last used `minutesAgo`.
        func device(_ udid: String, minutesAgo: Double, outside: Bool = false, reason: BootedSimulatorReason = .idle) -> BootedSimulator {
            BootedSimulator(
                udid: udid, name: "n", outside: outside, reason: outside ? .outside : reason,
                lastUsedAt: now.addingTimeInterval(-minutesAgo * 60))
        }

        /// One inventory look, and the eviction it started.
        @discardableResult
        func look(_ list: [BootedSimulator]) async -> (list: [BootedSimulator], cap: Int) {
            let result = await eviction.observe(list)
            await eviction.settled()
            return result
        }

        /// xcslot's shutdowns of the devices it was asked to power off.
        var expired: [String] {
            sims.requests.flatMap { request -> [String] in
                if case .expire(_, _, let shutdown) = request { return shutdown }
                return []
            }
        }
    }

    private static func run(
        booted: Set<String> = Set(devices), owned: Set<String> = Set(devices), _ body: (Rig) async throws -> Void
    ) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let simctl = EvictSimctl(booted: booted)
        let sims = FakeSimRegistry(owned.sorted().map { FakeSimRegistry.sim($0, worktree: temp.url.path, name: "ptr-p-w-\($0.prefix(1))") })
        sims.update { state in
            state.liveState = { simctl.isBooted($0) ? "Booted" : "Shutdown" }
            state.onShutdown = { udid in
                simctl.shutDown(udid)
                return true
            }
        }
        let usesRoot = temp.url.appending(path: "simulators", directoryHint: .isDirectory)
        let uses = SimulatorUses(), peerUses = SimulatorUses()
        uses.use(root: usesRoot)
        peerUses.use(root: usesRoot)
        let service = SimulatorService(
            simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(), warmGrace: .zero)
        await service.setUses(uses)
        let inputs = Inputs()
        let clock = ManualClock()
        let eviction = SimulatorEviction(
            shutdown: OwnedSimulatorShutdown(service: service, registry: sims, uses: uses),
            inputs: SimulatorEviction.Inputs(
                cap: { inputs.cap.withLock { $0 } },
                memoryHeld: {
                    inputs.memoryAsks.withLock { $0 += 1 }
                    return inputs.memory.withLock { $0 }
                },
                idleDeadlines: { inputs.deadlines.withLock { $0 } },
                isPinned: { udid in inputs.pinned.withLock { $0.contains(udid) } }),
            clock: clock, now: { inputs.date.withLock { $0 } })
        // Past the start-up grace: the devices' own uses decide.
        inputs.date.withLock { $0 = $0.addingTimeInterval(SimulatorEviction.idleGrace) }
        let rig = Rig(
            temp: temp, simctl: simctl, sims: sims, service: service, uses: uses, peerUses: peerUses, inputs: inputs,
            eviction: eviction, usesRoot: usesRoot, clock: clock)
        do { try await body(rig) } catch {
            await eviction.stop()
            await service.shutdownAll()
            throw error
        }
        await eviction.stop()
        await service.shutdownAll()
    }

    private static func params(_ udid: String) -> SimulatorDeviceParams {
        SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: udid)
    }

    // MARK: Cap

    @Test(arguments: [(8, 4), (16, 4), (32, 4), (64, 8), (128, 16)])
    func autoIsOnePer8GBAtLeastFour(gigabytes: UInt64, cap: Int) {
        #expect(ResolvedXcslot.autoSimBootCap(physicalMemory: gigabytes << 30) == cap)
        #expect(ResolvedXcslot().resolvedSimBootCap(physicalMemory: gigabytes << 30) == cap)
    }

    @Test func anOverrideWinsAndZeroIsOff() {
        #expect(ResolvedXcslot(simBootCap: 6).resolvedSimBootCap(physicalMemory: 64 << 30) == 6)
        #expect(ResolvedXcslot(simBootCap: 0).resolvedSimBootCap(physicalMemory: 64 << 30) == 0)
    }

    // MARK: Over the cap

    @Test func overTheCapTheLeastRecentlyUsedGoFirst() async throws {
        try await Self.run { rig in
            let list = [
                rig.device(deviceA, minutesAgo: 10), rig.device(deviceB, minutesAgo: 5), rig.device(deviceC, minutesAgo: 20),
                rig.device(deviceD, minutesAgo: 3),
            ]
            let (_, cap) = await rig.look(list)
            #expect(cap == 2)
            #expect(rig.simctl.shutdowns == [deviceC, deviceA])
            #expect(rig.expired == [deviceC, deviceA], "powered off by xcslot, as the idle shutdown")
        }
    }

    @Test func atTheCapNothingGoes() async throws {
        try await Self.run { rig in
            await rig.look([rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 30)])
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func outsideOnesCountButAreNeverShutDown() async throws {
        try await Self.run(owned: [deviceC]) { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            await rig.look([
                rig.device(deviceA, minutesAgo: 60, outside: true), rig.device(deviceB, minutesAgo: 60, outside: true),
                rig.device(deviceC, minutesAgo: 3),
            ])
            #expect(rig.simctl.shutdowns == [deviceC], "the owned one goes although only outside ones are over")
        }
    }

    @Test func nothingButOutsideOnesShutsNothingDown() async throws {
        try await Self.run(owned: []) { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            await rig.look([rig.device(deviceA, minutesAgo: 60, outside: true), rig.device(deviceB, minutesAgo: 60, outside: true)])
            #expect(rig.simctl.shutdowns.isEmpty)
            #expect(rig.sims.requests.isEmpty, "nothing evictable asks xcslot nothing")
        }
    }

    /// A restarted daemon sees an old `lastUsedAt` (the boot) before clients reconnect: nothing goes in its first 2 minutes.
    @Test func nothingIsEvictableUntilTwoMinutesAfterStart() async throws {
        try await Self.run { rig in
            let inputs = rig.inputs
            inputs.cap.withLock { $0 = 1 }
            let fresh = SimulatorEviction(
                shutdown: OwnedSimulatorShutdown(service: rig.service, registry: rig.sims, uses: rig.uses),
                inputs: SimulatorEviction.Inputs(cap: { inputs.cap.withLock { $0 } }, memoryHeld: { true }, idleDeadlines: { [:] }),
                clock: ManualClock(), now: { inputs.date.withLock { $0 } })
            let list = [rig.device(deviceA, minutesAgo: 600), rig.device(deviceB, minutesAgo: 600)]
            let (annotated, _) = await fresh.observe(list)
            await fresh.reclaim()
            await fresh.settled()
            #expect(rig.simctl.shutdowns.isEmpty)
            #expect(annotated.first?.nextShutdownAt == rig.now.addingTimeInterval(SimulatorEviction.idleGrace))
            inputs.date.withLock { $0 = $0.addingTimeInterval(SimulatorEviction.idleGrace) }
            _ = await fresh.observe(list)
            await fresh.settled()
            #expect(rig.simctl.shutdowns == [deviceA])
            await fresh.stop()
        }
    }

    /// A device that went down another way during the pass counts as gone: the pass stops once the count fits.
    @Test func thePassRecountsBeforeEachShutdown() async throws {
        try await Self.run { rig in
            let gated = GatedRegistry(rig.sims)
            let inputs = rig.inputs
            let eviction = SimulatorEviction(
                shutdown: OwnedSimulatorShutdown(service: rig.service, registry: gated, uses: rig.uses),
                inputs: SimulatorEviction.Inputs(cap: { inputs.cap.withLock { $0 } }, memoryHeld: { false }, idleDeadlines: { [:] }),
                clock: ManualClock(), now: { inputs.date.withLock { $0 } })
            inputs.date.withLock { $0 = $0.addingTimeInterval(SimulatorEviction.idleGrace) }
            inputs.cap.withLock { $0 = 2 }
            let list = [
                rig.device(deviceA, minutesAgo: 40), rig.device(deviceB, minutesAgo: 30), rig.device(deviceC, minutesAgo: 20),
                rig.device(deviceD, minutesAgo: 1),
            ]
            _ = await eviction.observe(list)
            #expect(await waitFor { gated.reached })
            // The person shut C down meanwhile: the next look lists A (still going down), B and D.
            _ = await eviction.observe([list[0], list[1], list[3]])
            gated.open()
            await eviction.settled()
            #expect(rig.simctl.shutdowns == [deviceA], "B stays: A and C going leaves 2")
            await eviction.stop()
        }
    }

    @Test func aDeviceUsedUnderTwoMinutesAgoStays() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            await rig.look([rig.device(deviceA, minutesAgo: 1.9), rig.device(deviceB, minutesAgo: 1)])
            #expect(rig.simctl.shutdowns.isEmpty)
            rig.inputs.date.withLock { $0 = $0.addingTimeInterval(10) }
            await rig.look([rig.device(deviceA, minutesAgo: 2), rig.device(deviceB, minutesAgo: 1)])
            #expect(rig.simctl.shutdowns == [deviceA])
        }
    }

    @Test(arguments: [BootedSimulatorReason.live, .test, .agent, .held])
    func aDeviceInUseIsNeverEvicted(reason: BootedSimulatorReason) async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            await rig.look([rig.device(deviceA, minutesAgo: 60, reason: reason), rig.device(deviceB, minutesAgo: 60, reason: reason)])
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func offEvictsNothing() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 0 }
            let (list, cap) = await rig.look(devices.map { rig.device($0, minutesAgo: 60) })
            #expect(cap == 0)
            #expect(rig.simctl.shutdowns.isEmpty)
            #expect(list.allSatisfy { $0.nextShutdownAt == nil })
        }
    }

    @Test func theSettingIsReadPerCheck() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 0 }
            let list = [rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 20)]
            await rig.look(list)
            #expect(rig.simctl.shutdowns.isEmpty)
            rig.inputs.cap.withLock { $0 = 1 }
            let (_, cap) = await rig.look(list)
            #expect(cap == 1)
            #expect(rig.simctl.shutdowns == [deviceA])
        }
    }

    // MARK: Between the look and the shutdown

    @Test func aHoldArrivingAfterTheLookKeepsIt() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            _ = try await rig.service.attach(Self.params(deviceA), holder: UUID(), wantsRing: false)
            await rig.look([rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 20)])
            #expect(rig.simctl.shutdowns == [deviceB], "the held one is skipped, the next one goes")
        }
    }

    @Test func aLeaseArrivingAfterTheLookKeepsIt() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            rig.sims.update { state in
                for index in state.sims.indices where state.sims[index].udid == deviceA { state.sims[index].leased = true }
            }
            await rig.look([rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 20)])
            #expect(rig.simctl.shutdowns == [deviceB])
            #expect(rig.simctl.isBooted(deviceA))
        }
    }

    @Test func anotherDaemonsUseKeepsIt() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            rig.peerUses.set([deviceA], from: .tabs)
            await rig.peerUses.settled()
            await rig.look([rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 20)])
            #expect(rig.simctl.shutdowns == [deviceB])
        }
    }

    @Test func thisDaemonsTabDoesNotKeepItAndIsPublishedAgainAfter() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            rig.uses.set([deviceA], from: .tabs)
            await rig.uses.settled()
            #expect(rig.store.isUsed(udid: deviceA) == true)
            await rig.look([rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 1)])
            #expect(rig.simctl.shutdowns == [deviceA])
            await rig.uses.settled()
            #expect(rig.store.isUsed(udid: deviceA) == true, "the tab's lock is taken again")
        }
    }

    @Test func aFailedPowerOffIsSkippedAndTriedAgainNextCheck() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            rig.sims.update { $0.failing = [deviceA] }
            let list = [rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 20), rig.device(deviceC, minutesAgo: 1)]
            await rig.look(list)
            #expect(rig.simctl.shutdowns == [deviceB], "the failed one is skipped for the next")
            rig.sims.update { $0.failing = [] }
            await rig.look([list[0], list[2]])
            #expect(rig.simctl.shutdowns == [deviceB, deviceA])
        }
    }

    // MARK: Memory

    @Test func underMemoryPressureOneGoesPerCheckBelowTheCap() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 4 }
            await rig.look([rig.device(deviceA, minutesAgo: 10), rig.device(deviceB, minutesAgo: 20), rig.device(deviceC, minutesAgo: 1)])
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns.isEmpty, "no memory hold, nothing goes below the cap")
            rig.inputs.memory.withLock { $0 = true }
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB])
            await rig.look([rig.device(deviceA, minutesAgo: 10), rig.device(deviceC, minutesAgo: 1)])
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB, deviceA])
            await rig.look([rig.device(deviceC, minutesAgo: 1)])
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB, deviceA], "a device used under 2 minutes ago stays")
        }
    }

    @Test func noReclaimWhenNothingIsEvictableOrTheCapIsOff() async throws {
        try await Self.run { rig in
            rig.inputs.memory.withLock { $0 = true }
            rig.inputs.cap.withLock { $0 = 4 }
            await rig.look([rig.device(deviceA, minutesAgo: 30, reason: .live), rig.device(deviceB, minutesAgo: 30, outside: true)])
            await rig.eviction.reclaim()
            #expect(rig.sims.requests.isEmpty)
            // Nothing to free: xcslot isn't asked (no `xcslot status` a minute for nothing).
            #expect(rig.inputs.memoryAsks.withLock { $0 } == 0)
            rig.inputs.cap.withLock { $0 = 0 }
            await rig.look([rig.device(deviceA, minutesAgo: 30)])
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func theMonitorReclaimsEveryMinute() async throws {
        let clock = ManualClock()
        try await Self.run { rig in
            let inputs = rig.inputs
            inputs.cap.withLock { $0 = 4 }
            inputs.memory.withLock { $0 = true }
            let eviction = SimulatorEviction(
                shutdown: OwnedSimulatorShutdown(service: rig.service, registry: rig.sims, uses: rig.uses),
                inputs: SimulatorEviction.Inputs(
                    cap: { inputs.cap.withLock { $0 } }, memoryHeld: { inputs.memory.withLock { $0 } }, idleDeadlines: { [:] }),
                clock: clock, now: { inputs.date.withLock { $0 } })
            inputs.date.withLock { $0 = $0.addingTimeInterval(SimulatorEviction.idleGrace) }
            _ = await eviction.observe([rig.device(deviceA, minutesAgo: 10)])
            let monitor = Task { await eviction.run() }
            defer { monitor.cancel() }
            #expect(await waitFor { clock.sleeperCount == 1 })
            #expect(rig.simctl.shutdowns.isEmpty)
            clock.advance(by: SimulatorEviction.interval)
            #expect(await waitFor { rig.simctl.shutdowns == [deviceA] })
            await eviction.stop()
        }
    }

    // MARK: Pins (#1306)

    @Test func overTheCapAPinnedOneNeverGoes() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            await rig.look([
                rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 40, reason: .kept), rig.device(deviceC, minutesAgo: 20),
            ])
            #expect(rig.simctl.shutdowns == [deviceA, deviceC], "the pinned one stays though least recently used, still over the cap")
        }
    }

    @Test func aPinPlacedAfterTheLookKeepsIt() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            rig.inputs.pinned.withLock { $0 = [deviceA] }
            await rig.look([rig.device(deviceA, minutesAgo: 30), rig.device(deviceB, minutesAgo: 20)])
            #expect(rig.simctl.shutdowns == [deviceB])
        }
    }

    @Test func memoryReclaimTakesAPinnedOneOnlyWhenNothingElseIsLeftAndAfterTenMinutesOfHold() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 4 }
            rig.inputs.memory.withLock { $0 = true }
            await rig.look([rig.device(deviceA, minutesAgo: 30, reason: .kept), rig.device(deviceB, minutesAgo: 20)])
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB], "the unpinned one first, though used more recently")
            await rig.look([rig.device(deviceA, minutesAgo: 30, reason: .kept)])
            await rig.eviction.reclaim()
            rig.clock.advance(by: .seconds(600))
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB], "not before the hold has lasted over 10 minutes")
            rig.clock.advance(by: .seconds(60))
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB, deviceA])
        }
    }

    @Test func pinnedOnesGoLeastRecentlyUsedFirstOnePerCheck() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 4 }
            rig.inputs.memory.withLock { $0 = true }
            let kept = [rig.device(deviceA, minutesAgo: 10, reason: .kept), rig.device(deviceB, minutesAgo: 50, reason: .kept)]
            await rig.look(kept)
            await rig.eviction.reclaim()
            rig.clock.advance(by: .seconds(660))
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB])
            await rig.look([kept[0]])
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceB, deviceA])
        }
    }

    @Test func anInterruptedHoldStartsTheTenMinutesOver() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 4 }
            rig.inputs.memory.withLock { $0 = true }
            await rig.look([rig.device(deviceA, minutesAgo: 30, reason: .kept)])
            await rig.eviction.reclaim()
            rig.clock.advance(by: .seconds(540))
            rig.inputs.memory.withLock { $0 = false }
            await rig.eviction.reclaim()
            rig.inputs.memory.withLock { $0 = true }
            await rig.eviction.reclaim()
            rig.clock.advance(by: .seconds(540))
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns.isEmpty, "18 minutes held, but not 10 in a row")
            rig.clock.advance(by: .seconds(120))
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns == [deviceA])
        }
    }

    @Test func aPinnedOneUnderTwoMinutesUsedOrOutsideNeverGoes() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 4 }
            rig.inputs.memory.withLock { $0 = true }
            await rig.look([rig.device(deviceA, minutesAgo: 1, reason: .kept)])
            await rig.eviction.reclaim()
            rig.clock.advance(by: .seconds(1200))
            await rig.eviction.reclaim()
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    /// Over the cap a pinned one goes as soon as its pin ends (its last use is old): that is its forecast, unless the idle
    /// shutdown comes first.
    @Test func overTheCapAPinnedOnesNextShutdownIsThePinsEnd() async throws {
        try await Self.run(booted: []) { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            let until = rig.now.addingTimeInterval(30 * 60)
            rig.inputs.deadlines.withLock { $0 = [deviceA: rig.now.addingTimeInterval(90 * 60), deviceC: rig.now.addingTimeInterval(60)] }
            var old = rig.device(deviceA, minutesAgo: 60, reason: .kept)
            old.keptUntil = until
            var fresh = rig.device(deviceB, minutesAgo: 0, reason: .kept)
            fresh.keptUntil = rig.now.addingTimeInterval(60)
            var soon = rig.device(deviceC, minutesAgo: 60, reason: .kept)
            soon.keptUntil = until
            let (list, _) = await rig.eviction.observe([old, fresh, soon])
            let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.udid, $0.nextShutdownAt) })
            #expect(byID[deviceA] == until)
            #expect(byID[deviceB] == rig.now.addingTimeInterval(SimulatorEviction.idleGrace), "its last use is the later")
            #expect(byID[deviceC] == rig.now.addingTimeInterval(60), "the idle shutdown first")
            await rig.eviction.settled()
        }
    }

    @Test func aPinnedOnesNextShutdownIsTheIdleShutdownsAfterThePin() async throws {
        try await Self.run(booted: []) { rig in
            rig.inputs.cap.withLock { $0 = 1 }
            let after = rig.now.addingTimeInterval(50 * 60)
            rig.inputs.deadlines.withLock { $0 = [deviceA: after] }
            let (list, _) = await rig.eviction.observe([
                rig.device(deviceA, minutesAgo: 30, reason: .kept), rig.device(deviceB, minutesAgo: 30, reason: .kept),
            ])
            #expect(list.first { $0.udid == deviceA }?.nextShutdownAt == after, "not in the over-cap line")
            #expect(list.first { $0.udid == deviceB }?.nextShutdownAt == nil)
            await rig.eviction.settled()
        }
    }

    // MARK: Restart

    /// Nothing is persisted: a restarted daemon rebuilds the inventory from `simctl` and the registry, and eviction resumes
    /// once the devices it first sees (used "now") are past the grace.
    @Test func aRestartedDaemonRebuildsTheInventoryAndEvictionResumes() async throws {
        try await Self.run { rig in
            rig.inputs.cap.withLock { $0 = 3 }
            await rig.eviction.stop()
            await rig.service.shutdownAll()
            let service = SimulatorService(
                simctl: rig.simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(), warmGrace: .zero)
            let uses = SimulatorUses()
            uses.use(root: rig.usesRoot)
            await service.setUses(uses)
            let inputs = rig.inputs
            let eviction = SimulatorEviction(
                shutdown: OwnedSimulatorShutdown(service: service, registry: rig.sims, uses: uses),
                inputs: SimulatorEviction.Inputs(cap: { inputs.cap.withLock { $0 } }, memoryHeld: { false }, idleDeadlines: { [:] }),
                clock: ManualClock(), now: { inputs.date.withLock { $0 } })
            let caps = Mutex<[Int]>([])
            let booted = BootedSimulators(
                simctl: rig.simctl, registry: rig.sims,
                context: BootedSimulators.Context(holds: { [:] }, usedByAnotherDaemon: { _ in false }, sessions: { ([], []) }),
                clock: ManualClock(), now: { inputs.date.withLock { $0 } },
                publish: { list in
                    let cap = await eviction.observe(list).cap
                    caps.withLock { $0.append(cap) }
                })
            await booted.refresh(sample: false)
            await eviction.settled()
            #expect(caps.withLock { $0 } == [3])
            #expect(rig.simctl.shutdowns.isEmpty, "first seen = just used")
            inputs.date.withLock { $0 = $0.addingTimeInterval(SimulatorEviction.idleGrace) }
            await booted.refresh(sample: false)
            await eviction.settled()
            #expect(rig.simctl.shutdowns == [deviceA])
            await booted.stop()
            await eviction.stop()
            await service.shutdownAll()
            await uses.close()
        }
    }

    // MARK: nextShutdownAt

    @Test func nextShutdownIsTheEarlierOfTheLineAndTheIdleShutdown() async throws {
        try await Self.run(booted: []) { rig in
            rig.inputs.cap.withLock { $0 = 2 }
            let idleAt = rig.now.addingTimeInterval(5 * 60)
            rig.inputs.deadlines.withLock { $0 = [deviceA: idleAt, deviceD: rig.now.addingTimeInterval(30)] }
            let (list, _) = await rig.eviction.observe([
                rig.device(deviceA, minutesAgo: 1), rig.device(deviceB, minutesAgo: 0.5),
                rig.device(deviceC, minutesAgo: 30, reason: .live), rig.device(deviceD, minutesAgo: 0.1, outside: true),
            ])
            let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.udid, $0.nextShutdownAt) })
            // Over by 2: A and B are next in line, each 2 minutes after its last use.
            #expect(byID[deviceA] == rig.now.addingTimeInterval(60))
            #expect(byID[deviceB] == rig.now.addingTimeInterval(90))
            #expect(byID[deviceC] == .some(nil), "in use")
            #expect(byID[deviceD] == .some(nil), "never an outside one")
            #expect(list.map(\.nextShutdownOverCap) == [true, true, nil, nil], "the cap's line, ahead of the idle shutdown")
            rig.inputs.cap.withLock { $0 = 4 }
            let (under, _) = await rig.eviction.observe([rig.device(deviceA, minutesAgo: 1), rig.device(deviceB, minutesAgo: 0.5)])
            #expect(under.first { $0.udid == deviceA }?.nextShutdownAt == idleAt, "under the cap only the idle shutdown")
            #expect(under.first { $0.udid == deviceB }?.nextShutdownAt == nil)
            #expect(under.map(\.nextShutdownOverCap) == [false, nil], "the idle shutdown's")
            await rig.eviction.settled()
        }
    }

    // MARK: Person shutdown

    @Test func thePersonShutsDownAnOwnedOneEvenWhileHeld() async throws {
        try await Self.run { rig in
            _ = try await rig.service.attach(Self.params(deviceA), holder: UUID(), wantsRing: false)
            try await rig.service.personShutdown(udid: deviceA)
            #expect(rig.simctl.shutdowns == [deviceA])
            #expect(await !rig.service.isInUse(udid: deviceA), "torn down first")
        }
    }

    @Test func thePersonShutsDownAnOutsideOneDetachedFirst() async throws {
        try await Self.run(owned: []) { rig in
            _ = try await rig.service.attach(Self.params(deviceB), holder: UUID(), wantsRing: false)
            try await rig.service.personShutdown(udid: deviceB)
            #expect(rig.simctl.shutdowns == [deviceB])
            #expect(await !rig.service.isInUse(udid: deviceB))
            #expect(rig.sims.requests.isEmpty, "simctl's own shutdown, not xcslot's")
        }
    }

    @Test func shuttingDownADeviceNotBootedDoesNothing() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            try await rig.service.personShutdown(udid: deviceB)
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func aFailedDeviceListIsUnavailable() async throws {
        try await Self.run { rig in
            rig.simctl.listFails.withLock { $0 = true }
            await #expect(throws: ProtocolError.self) { try await rig.service.personShutdown(udid: deviceA) }
            do { try await rig.service.personShutdown(udid: deviceA) } catch let error as ProtocolError {
                #expect(error.code == .simulatorUnavailable)
            }
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func anInvalidUDIDIsRefused() async throws {
        try await Self.run { rig in
            await #expect(throws: ProtocolError(code: .invalidRequest, message: "Not a simulator id")) {
                try await rig.service.personShutdown(udid: "-rf")
            }
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }
}
