import Darwin
import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// A device list that follows `shutdown`.
private final class IdleSimctl: SimctlRunning, Sendable {
    private struct State {
        var booted: Set<String>
        var calls: [[String]] = []
        var listFails = false
        var shutdownFails = false
    }

    private let state: Mutex<State>

    init(booted: Set<String>) { state = Mutex(State(booted: booted)) }

    var calls: [[String]] { state.withLock { $0.calls } }
    var shutdowns: [String] { calls.filter { $0.first == "shutdown" }.map { $0[1] } }
    var lists: Int { calls.filter { $0.first == "list" }.count }
    func failList(_ fails: Bool) { state.withLock { $0.listFails = fails } }
    func failShutdown(_ fails: Bool) { state.withLock { $0.shutdownFails = fails } }
    /// xcslot's `simctl shutdown` (`FakeSimRegistry.onShutdown`): recorded like the service's; false when it fails.
    func xcslotShutdown(_ udid: String) -> Bool {
        state.withLock { state in
            state.calls.append(["shutdown", udid])
            guard !state.shutdownFails else { return false }
            state.booted.remove(udid)
            return true
        }
    }

    func isBooted(_ udid: String) -> Bool { state.withLock { $0.booted.contains(udid) } }

    func set(_ udid: String, booted: Bool) {
        state.withLock { if booted { $0.booted.insert(udid) } else { $0.booted.remove(udid) } }
    }

    func run(_ arguments: [String]) async throws -> Data {
        try state.withLock { state in
            state.calls.append(arguments)
            if arguments.first == "shutdown" {
                if state.shutdownFails { throw SimctlError.failed(status: 1, message: "busy") }
                state.booted.remove(arguments[1])
                return Data()
            }
            if state.listFails { throw SimctlError.timedOut }
            let udids = [SimulatorIdleShutdownTests.mine, SimulatorIdleShutdownTests.other]
            let entries = udids.map {
                #"{"udid":"\#($0)","name":"n","state":"\#(state.booted.contains($0) ? "Booted" : "Shutdown")"}"#
            }.joined(separator: ",")
            // watchOS: private simulators are not only iOS ones.
            return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.watchOS-27-0":[\#(entries)]}}"#.utf8)
        }
    }
}

/// What a test changes between checks.
private final class Inputs: Sendable {
    let minutes = Mutex(20)
    let shown = Mutex<Set<String>>([])
    /// Pins by uppercased udid (#1306).
    let kept = Mutex<[String: Date]>([:])
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorIdleShutdownTests {
    static let mine = "AAAAAAAA-0000-4000-8000-000000000001"
    static let other = "BBBBBBBB-0000-4000-8000-000000000002"

    private struct Rig {
        let temp: TempDir
        let sims: FakeSimRegistry
        let simctl: IdleSimctl
        let service: SimulatorService
        let clock: ManualClock
        let inputs: Inputs
        let monitor: SimulatorIdleShutdown
        let uses: SimulatorUses
        /// A second daemon of this home.
        let peer: SimulatorService
        let peerUses: SimulatorUses
        /// This home's use locks (`PercolatorPaths.simulatorState`).
        let usesRoot: URL
        var store: SimUseStore { SimUseStore(root: usesRoot) }

        /// One check `after` the previous one.
        func check(after: Duration = .zero) async {
            clock.advance(by: after)
            await monitor.check()
        }

        /// xcslot's lease of `mine` as `sim list` reports it (nil = unprobeable).
        func lease(_ leased: Bool?) {
            sims.update { state in
                for index in state.sims.indices where state.sims[index].udid == SimulatorIdleShutdownTests.mine {
                    state.sims[index].leased = leased
                }
            }
        }
    }

    private static func run(
        register: Bool = true, name: String? = "ptr-p-w-iPhone 17", booted: Set<String> = [mine], usesKnown: Bool = true,
        _ body: (Rig) async throws -> Void
    ) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let simctl = IdleSimctl(booted: booted)
        let sims = FakeSimRegistry(register ? [FakeSimRegistry.sim(mine, worktree: temp.url.path, name: name, lastUsed: Date())] : [])
        sims.update { state in
            state.liveState = { simctl.isBooted($0) ? "Booted" : "Shutdown" }
            state.onShutdown = { simctl.xcslotShutdown($0) }
        }
        let usesRoot = temp.url.appending(path: "simulators", directoryHint: .isDirectory)
        let service = SimulatorService(
            simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(), warmGrace: .zero)
        let clock = ManualClock(), inputs = Inputs()
        let uses = SimulatorUses(), peerUses = SimulatorUses()
        if usesKnown { uses.use(root: usesRoot) }
        peerUses.use(root: usesRoot)
        let peer = SimulatorService(
            simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(), warmGrace: .zero)
        await service.setUses(uses)
        await peer.setUses(peerUses)
        let monitor = SimulatorIdleShutdown(
            service: service, registry: sims, minutes: { inputs.minutes.withLock { $0 } },
            shownUDIDs: { inputs.shown.withLock { $0 } }, uses: uses, clock: clock,
            keptUntil: { udid in inputs.kept.withLock { $0[udid] } })
        let rig = Rig(
            temp: temp, sims: sims, simctl: simctl, service: service, clock: clock, inputs: inputs, monitor: monitor,
            uses: uses, peer: peer, peerUses: peerUses, usesRoot: usesRoot)
        do { try await body(rig) } catch {
            await service.shutdownAll()
            await peer.shutdownAll()
            throw error
        }
        await service.shutdownAll()
        await peer.shutdownAll()
    }

    private static func params(_ udid: String = mine) -> SimulatorDeviceParams {
        SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: udid)
    }

    /// `block` makes the other daemon use the device and returns what ends it.
    private func expectPeerBlocks(_ block: (Rig) async throws -> () async throws -> Void) async throws {
        try await Self.run { rig in
            await rig.check()
            let unblock = try await block(rig)
            await rig.peerUses.settled()
            await rig.check(after: .seconds(19 * 60))
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            try await unblock()
            await rig.peerUses.settled()
            await rig.check(after: .seconds(60))
            await rig.check(after: .seconds(19 * 60))
            #expect(rig.simctl.shutdowns.isEmpty, "idle starts over once the other daemon lets go")
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    /// `BootedSimulator.nextShutdownAt`'s idle half (#1305): the time left of each device seen unused.
    @Test func deadlinesCountDownFromWhenItWasFirstSeenUnused() async throws {
        try await Self.run { rig in
            #expect(await rig.monitor.deadlines().isEmpty, "nothing seen yet")
            await rig.check()
            await rig.check(after: .seconds(5 * 60))
            let before = Date()
            let deadline = try #require(await rig.monitor.deadlines()[Self.mine])
            let after = Date()
            #expect(deadline >= before.addingTimeInterval(15 * 60) && deadline <= after.addingTimeInterval(15 * 60))
            rig.inputs.minutes.withLock { $0 = 0 }
            await rig.check(after: .seconds(60))
            #expect(await rig.monitor.deadlines().isEmpty, "off")
        }
    }

    /// A pin keeps it booted (#1306); its deadline counts from the pin's end, and idle starts over once it ends.
    @Test func aPinKeepsItBootedAndItsDeadlineFollowsThePin() async throws {
        let until = Date().addingTimeInterval(45 * 60)
        try await expectBlocked { _, rig in
            rig.inputs.kept.withLock { $0 = [Self.mine: until] }
            await rig.monitor.check()
            #expect(await rig.monitor.deadlines()[Self.mine] == until.addingTimeInterval(20 * 60))
            return { rig.inputs.kept.withLock { $0 = [:] } }
        }
    }

    @Test func anotherDaemonsHoldKeepsItBooted() async throws {
        try await expectPeerBlocks { rig in
            let holder = UUID()
            _ = try await rig.peer.attach(Self.params(), holder: holder, wantsRing: false)
            return { try await rig.peer.release(Self.params(), holder: holder) }
        }
    }

    @Test func anotherDaemonsTabKeepsItBootedWhateverTheCase() async throws {
        try await expectPeerBlocks { rig in
            rig.peerUses.set([Self.mine.lowercased()], from: .tabs)
            return { rig.peerUses.set([], from: .tabs) }
        }
    }

    @Test func aStoppedDaemonNoLongerKeepsItBooted() async throws {
        try await expectPeerBlocks { rig in
            rig.peerUses.set([Self.mine], from: .tabs)
            return { await rig.peerUses.close() }
        }
    }

    @Test func aDeviceBothHoldAndShowStaysUsedUntilBothEnd() async throws {
        try await Self.run { rig in
            rig.peerUses.set([Self.mine], from: .tabs)
            _ = try await rig.peer.attach(Self.params(), holder: UUID(), wantsRing: false)
            rig.peerUses.set([], from: .tabs)
            await rig.peerUses.settled()
            #expect(rig.store.isUsed(udid: Self.mine) == true)
            await rig.peer.shutdownAll()
            await rig.peerUses.settled()
            #expect(rig.store.isUsed(udid: Self.mine) == false)
        }
    }

    @Test func holdsTakenBeforeTheStoreIsKnownArePublishedOnceItIs() async throws {
        try await Self.run(usesKnown: false) { rig in
            _ = try await rig.service.attach(Self.params(), holder: UUID(), wantsRing: false)
            await rig.uses.settled()
            #expect(rig.store.isUsed(udid: Self.mine) == false)
            rig.uses.use(root: rig.usesRoot)
            await rig.uses.settled()
            #expect(rig.store.isUsed(udid: Self.mine) == true)
        }
    }

    @Test func aUsePublishedWhileAnotherDaemonShutsItDownIsTakenAtTheNextCheck() async throws {
        try await Self.run { rig in
            let claim = try #require(try rig.store.claim(udid: Self.mine))
            await rig.check()
            rig.uses.set([Self.mine], from: .tabs)
            await rig.uses.settled()
            claim.release()
            #expect(rig.store.isUsed(udid: Self.mine) == false)
            await rig.check()
            await rig.uses.settled()
            #expect(rig.store.isUsed(udid: Self.mine) == true)
        }
    }

    @Test func aLockThatCannotBeTakenRefusesTheClaimAndIsPublishedOnceItCan() async throws {
        try await Self.run { rig in
            let lock = rig.usesRoot.appending(path: "uses/\(Self.mine).lock")
            try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
            await rig.check()
            rig.uses.set([Self.mine], from: .tabs)
            #expect(await rig.uses.claim(udid: Self.mine) == nil)
            #expect(await rig.uses.isUsed(udid: Self.mine), "unknown counts as used")
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            try FileManager.default.removeItem(at: lock)
            rig.uses.refresh()
            await rig.uses.settled()
            #expect(rig.store.isUsed(udid: Self.mine) == true)
        }
    }

    @Test func theDeviceIsClaimedWhileItIsShutDownAndFreeAfterwards() async throws {
        try await Self.run { rig in
            let store = rig.store
            let claimed = Mutex<Bool?>(nil)
            await rig.service.setOnDetach { _ in
                claimed.withLock { $0 = (try? store.share(udid: Self.mine)) == nil }
            }
            await rig.check()
            await rig.check(after: .seconds(20 * 60))
            #expect(claimed.withLock { $0 } == true)
            #expect(store.isUsed(udid: Self.mine) == false)
        }
    }

    @Test func aPrivateSimulatorIsShutDownOnceAfterTwentyIdleMinutes() async throws {
        try await Self.run { rig in
            await rig.check()
            await rig.check(after: .seconds(19 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine])
            await rig.check(after: .seconds(30 * 60))
            #expect(rig.simctl.shutdowns == [Self.mine])
            #expect(rig.simctl.lists == 4, "one list per check")
            #expect(rig.sims.requests.contains(.expire(prefix: nil, delete: .none, shutdown: [Self.mine])), "xcslot shuts it down")
        }
    }

    /// `block` starts what keeps the device in use and returns what ends it.
    private func expectBlocked(
        _ block: (_ service: SimulatorService, _ rig: Rig) async throws -> () async throws -> Void
    ) async throws {
        try await Self.run { rig in
            await rig.check()
            let unblock = try await block(rig.service, rig)
            await rig.check(after: .seconds(19 * 60))
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            try await unblock()
            await rig.check(after: .seconds(60))
            await rig.check(after: .seconds(19 * 60))
            #expect(rig.simctl.shutdowns.isEmpty, "idle starts over once the blocker goes")
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    @Test func aDeviceLeaseKeepsItBooted() async throws {
        try await expectBlocked { _, rig in
            rig.lease(true)
            return { rig.lease(false) }
        }
    }

    @Test func anAttachHoldKeepsItBooted() async throws {
        try await expectBlocked { service, _ in
            let holder = UUID()
            let params = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: Self.mine)
            _ = try await service.attach(params, holder: holder, wantsRing: false)
            return { try await service.release(params, holder: holder) }
        }
    }

    @Test func anOpenTabKeepsItBootedWhateverTheCase() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.inputs.shown.withLock { $0 = [Self.mine.lowercased()] }
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            rig.inputs.shown.withLock { $0 = [] }
            await rig.check(after: .seconds(60))
            await rig.check(after: .seconds(19 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    @Test func anUnreadableLeaseCountsAsHeld() async throws {
        try await Self.run { rig in
            rig.lease(nil)
            await rig.check()
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func aDeviceThatWentDownStartsOverWhenBootedAgain() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.simctl.set(Self.mine, booted: false)
            await rig.check(after: .seconds(60))
            rig.simctl.set(Self.mine, booted: true)
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            await rig.check(after: .seconds(20 * 60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    @Test func anUnregisteredSimulatorIsNeverShutDownNorListed() async throws {
        try await Self.run(register: false) { rig in
            await rig.check()
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.calls.isEmpty)
        }
    }

    @Test func aRegistrationWithoutANameIsNeverShutDownNorListed() async throws {
        try await Self.run(name: nil) { rig in
            await rig.check()
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.calls.isEmpty)
        }
    }

    @Test func onlyTheRegisteredSimulatorIsShutDown() async throws {
        try await Self.run(booted: [Self.mine, Self.other]) { rig in
            await rig.check()
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    @Test func zeroTurnsItOffAndAChangeAppliesAtTheNextCheck() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.inputs.minutes.withLock { $0 = 0 }
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            #expect(rig.simctl.lists == 1)
            rig.inputs.minutes.withLock { $0 = 5 }
            await rig.check(after: .seconds(60))
            await rig.check(after: .seconds(4 * 60))
            #expect(rig.simctl.shutdowns.isEmpty, "time spent off doesn't count")
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    @Test func aShorterTimeCountsTheIdleTimeAlreadySeen() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.inputs.minutes.withLock { $0 = 5 }
            await rig.check(after: .seconds(10 * 60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    /// Whoever drives a booted private simulator, it is in use: never expired for lack of an xcslot run (#1019). xcslot
    /// records it (`sim expire`) once its use is an hour old.
    @Test(arguments: [20, 0]) func aBootedPrivateSimulatorsUseIsRecorded(minutes: Int) async throws {
        try await Self.run(register: false) { rig in
            let old = Date(timeIntervalSinceNow: -2 * 3600)
            rig.sims.update {
                $0.sims = [FakeSimRegistry.sim(Self.mine, name: "ptr-p-w-iPhone 17", lastUsed: old)]
            }
            rig.inputs.minutes.withLock { $0 = minutes }
            await rig.check()
            #expect(rig.sims.requests.contains(.expire(prefix: "ptr-", delete: .none, shutdown: [])))
        }
    }

    @Test func aRecentUseOrAShutDownDeviceIsNotRecordedAgain() async throws {
        try await Self.run(register: false, booted: [Self.other]) { rig in
            let old = Date(timeIntervalSinceNow: -2 * 3600)
            rig.sims.update {
                $0.sims = [
                    FakeSimRegistry.sim(Self.mine, name: "ptr-p-w-iPhone 17", lastUsed: old),
                    FakeSimRegistry.sim(Self.other, name: "ptr-p-w-iPad", lastUsed: Date()),
                ]
            }
            rig.inputs.minutes.withLock { $0 = 0 }
            await rig.check()
            #expect(!rig.sims.requests.contains { if case .expire = $0 { true } else { false } })
        }
    }

    @Test func anXcslotThatCannotBeRunShutsNothingDown() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.sims.update { $0.unavailable = true }
            let lists = rig.simctl.lists
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            #expect(rig.simctl.lists == lists, "an unreadable registry names none")
        }
    }

    @Test func aFailedListSkipsTheCheck() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.simctl.failList(true)
            await rig.check(after: .seconds(60 * 60))
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns.isEmpty)
            rig.simctl.failList(false)
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine])
        }
    }

    /// xcslot's refusal (a busy name lock, a `simctl` failure) comes after the teardown: the still idle device is tried
    /// again at the next check, never left booted a whole period more.
    @Test func aRefusedShutdownIsRetriedAtTheNextCheck() async throws {
        try await Self.run { rig in
            await rig.check()
            rig.simctl.failShutdown(true)
            await rig.check(after: .seconds(20 * 60))
            #expect(rig.simctl.shutdowns == [Self.mine], "tried and refused")
            #expect(rig.simctl.isBooted(Self.mine))
            rig.simctl.failShutdown(false)
            await rig.check(after: .seconds(60))
            #expect(rig.simctl.shutdowns == [Self.mine, Self.mine])
            #expect(!rig.simctl.isBooted(Self.mine))
        }
    }

    @Test func anAttachDuringTheTeardownKeepsItBooted() async throws {
        try await Self.run { rig in
            let service = rig.service, holder = UUID()
            let params = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: Self.mine)
            await service.setOnDetach { _ in
                do { _ = try await service.attach(params, holder: holder, wantsRing: false) } catch {
                    Issue.record(error)
                }
            }
            await rig.check()
            await rig.check(after: .seconds(20 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
            #expect(await service.holders(udid: Self.mine) == [holder])
            // The service's own shutdown at the end of the test must not attach again.
            await service.setOnDetach { _ in }
        }
    }

    @Test func aClosedServiceShutsNothingDown() async throws {
        try await Self.run { rig in
            await rig.check()
            await rig.service.shutdownAll()
            await rig.check(after: .seconds(60 * 60))
            #expect(rig.simctl.shutdowns.isEmpty)
        }
    }

    @Test func theDaemonLeavesASimulatorShownInATabAndShutsItDownAfterwards() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let environment = await StubClaude.environment()
        let simctl = IdleSimctl(booted: [Self.mine])
        let sims = FakeSimRegistry([FakeSimRegistry.sim(Self.mine, worktree: temp.url.path, name: "ptr-p-w-iPhone 17", lastUsed: Date())])
        sims.update { state in
            state.liveState = { simctl.isBooted($0) ? "Booted" : "Shutdown" }
            state.onShutdown = { simctl.xcslotShutdown($0) }
        }
        let clock = ManualClock()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { environment }, terminalShell: nil, registry: ProcessGroupRegistry(),
            simctl: simctl, simWorkerFactory: { _ in StubWorker() }, simulatorIdleClock: clock, simulatorRegistry: sims)
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        do {
            let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
            let session = try #require(try await client.addProjectWithRootSession(path: repo.path)?.session)
            let opened = try await client.request(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: session, udid: Self.mine)))
            guard case .simulatorTab(let tab) = opened else {
                Issue.record("no tab: \(opened)")
                throw CancellationError()
            }
            func check(after: Duration) async {
                await clock.waitForSleepers()
                clock.advance(by: after)
                await clock.waitForSleepers()
            }
            await check(after: .seconds(60))
            await check(after: .seconds(60 * 60))
            #expect(simctl.shutdowns.isEmpty)
            let uses = SimUseStore(root: paths.simulatorState)
            // The daemon takes the lock on its uses' own queue, behind the tab's change.
            #expect(await waitFor { uses.isUsed(udid: Self.mine) == true }, "other daemons see the tab")
            _ = try await client.request(
                .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session, tabID: tab, udid: Self.other)))
            await check(after: .seconds(60))
            await check(after: .seconds(20 * 60))
            #expect(simctl.shutdowns == [Self.mine])
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
        #expect(clock.sleeperCount == 0, "the checks stop with the daemon")
        let uses = SimUseStore(root: paths.simulatorState)
        #expect(uses.isUsed(udid: Self.other) == false, "a stopped daemon holds nothing")
    }

    @Test func itChecksEveryMinuteUntilCancelled() async throws {
        try await Self.run { rig in
            let monitor = rig.monitor
            let loop = Task { await monitor.run() }
            await rig.clock.waitForSleepers()
            #expect(rig.simctl.calls.isEmpty)
            rig.clock.advance(by: .seconds(59))
            #expect(rig.clock.sleeperCount == 1)
            rig.clock.advance(by: .seconds(1))
            await rig.clock.waitForSleepers()
            #expect(rig.simctl.lists == 1)
            for _ in 0..<20 {
                rig.clock.advance(by: .seconds(60))
                await rig.clock.waitForSleepers()
            }
            #expect(rig.simctl.shutdowns == [Self.mine])
            loop.cancel()
            await loop.value
        }
    }
}
