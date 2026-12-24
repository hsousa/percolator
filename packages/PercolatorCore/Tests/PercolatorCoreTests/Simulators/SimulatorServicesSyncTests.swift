import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

private let deviceA = "AAAAAAAA-0000-4000-8000-00000000000A"
private let deviceB = "BBBBBBBB-0000-4000-8000-00000000000B"

/// Booted devices that follow `boot`/`shutdown` (the service's) and xcslot's power-off (`FakeSimRegistry.onShutdown`).
private final class BootSimctl: SimctlRunning, Sendable {
    private let state: Mutex<(booted: Set<String>, commands: [[String]])>

    init(booted: Set<String>) { state = Mutex((booted, [])) }

    var commands: [[String]] { state.withLock { $0.commands } }
    var boots: [String] { commands.filter { $0.first == "boot" }.map { $0[1] } }
    func isBooted(_ udid: String) -> Bool { state.withLock { $0.booted.contains(udid) } }
    func shutDown(_ udid: String) { _ = state.withLock { $0.booted.remove(udid) } }
    /// A boot nobody here ran (a test run booting it).
    func bootOutside(_ udid: String) { _ = state.withLock { $0.booted.insert(udid) } }

    func run(_ arguments: [String]) async throws -> Data {
        state.withLock { $0.commands.append(arguments) }
        switch arguments.first {
        case "boot":
            state.withLock { _ = $0.booted.insert(arguments[1]) }
            return Data()
        case "shutdown":
            shutDown(arguments[1])
            return Data()
        case "bootstatus":
            return Data()
        default:
            let entries = state.withLock { state in
                [deviceA, deviceB].map { #"{"udid":"\#($0)","name":"n","state":"\#(state.booted.contains($0) ? "Booted" : "Shutdown")","isAvailable":true}"# }
            }
            return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entries.joined(separator: ","))]}}"#.utf8)
        }
    }
}

/// Each checkout's settings, as the daemon would read them.
private final class Checkouts: Sendable {
    let value: Mutex<[String: SimulatorServiceSettings]>

    init(_ initial: [String: SimulatorServiceSettings]) { value = Mutex(initial) }

    func withLock<T>(_ body: (inout [String: SimulatorServiceSettings]) -> T) -> T { value.withLock { body(&$0) } }
}

private final class Looks: Sendable {
    let asked = Mutex<[SimulatorEntitlements.Look]>([])
}

/// The registry push (#1322, ADR 0045): a checkout's resolved services reach its private simulators' registry entries; a
/// booted one whose set changed reboots only once nothing uses it.
@Suite(.timeLimit(.minutes(1))) struct SimulatorServicesSyncTests {
    private struct Rig {
        let temp: TempDir
        let simctl: BootSimctl
        let sims: FakeSimRegistry
        let service: SimulatorService
        let reboots: SimulatorServicesReboot
        let sync: SimulatorServicesSync
        let settings: Checkouts
        let clock: ManualClock
        /// The looks the settings were asked with, in order.
        let looks: Looks
        var worktree: String { temp.url.path }

        func set(_ overrides: [String: Bool], for worktree: String? = nil) {
            settings.withLock { $0[worktree ?? self.worktree] = SimulatorServiceSettings(overrides: overrides) }
        }

        func entry(_ udid: String) -> SlotsSimList.Sim? { sims.sims.first { $0.udid == udid } }

        /// The `sim services` calls that set a list.
        var sets: [(String, [String: Bool])] {
            sims.requests.compactMap { request in
                if case .services(let udid, let overrides?) = request { return (udid, overrides) }
                return nil
            }
        }

        /// The lists sent for new simulators, in order.
        var stores: [(String, [String: Bool])] {
            sims.requests.compactMap { request in
                if case .checkoutServices(let worktree, let overrides) = request { return (worktree, overrides) }
                return nil
            }
        }

        func device(_ udid: String, reason: BootedSimulatorReason) -> BootedSimulator {
            BootedSimulator(udid: udid, name: "n", outside: false, reason: reason)
        }

        /// `simulator.boot`.
        func open(_ udid: String) async throws {
            try await service.boot(SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: udid))
        }

        /// The devices whose stored list xcslot was asked to write (or read), no change.
        var writes: [String] {
            sims.requests.compactMap { request in
                if case .services(let udid, nil) = request { return udid }
                return nil
            }
        }

        func look(_ list: [BootedSimulator]) async {
            await reboots.observe(list)
            await reboots.settled()
        }
    }

    private static func run(booted: Set<String> = [], bootGate: Gate? = nil, settingsGate: Gate? = nil, _ body: (Rig) async throws -> Void) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let simctl = BootSimctl(booted: booted)
        let worktree = temp.url.path
        let sims = FakeSimRegistry([
            FakeSimRegistry.sim(deviceA, worktree: worktree, name: "ptr-p-a", servicesOff: SlotsSimServices.defaultOff),
            // Not private: never slimmed (xcslot lists no off-list for it).
            FakeSimRegistry.sim(deviceB, worktree: worktree, name: "mine"),
        ])
        sims.update { state in
            state.liveState = { simctl.isBooted($0) ? "Booted" : "Shutdown" }
            state.onShutdown = { udid in
                simctl.shutDown(udid)
                return true
            }
        }
        let usesRoot = temp.url.appending(path: "simulators", directoryHint: .isDirectory)
        let uses = SimulatorUses()
        uses.use(root: usesRoot)
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(), warmGrace: .zero)
        await service.setUses(uses)
        let reboots = SimulatorServicesReboot(
            shutdown: OwnedSimulatorShutdown(service: service, registry: sims, uses: uses), registry: sims,
            boot: {
                await bootGate?.wait()
                try await service.boot(udid: $0)
            })
        let settings = Checkouts([worktree: SimulatorServiceSettings()])
        let clock = ManualClock()
        let looks = Looks()
        let sync = SimulatorServicesSync(
            registry: sims, reboots: reboots, clock: clock, checkouts: { settings.withLock { $0.keys.sorted() } },
            settings: { worktree, look in
                looks.asked.withLock { $0.append(look) }
                await settingsGate?.wait()
                return settings.withLock { $0[worktree] }
            })
        await service.setBeforeBoot { [weak sync] in await sync?.prepareBoot(udid: $0) }
        let rig = Rig(
            temp: temp, simctl: simctl, sims: sims, service: service, reboots: reboots, sync: sync, settings: settings, clock: clock,
            looks: looks)
        do { try await body(rig) } catch {
            await reboots.stop()
            await service.shutdownAll()
            throw error
        }
        await reboots.stop()
        await service.shutdownAll()
    }

    // MARK: Push

    @Test func aKeptServiceReachesThePrivateEntryAndRemovingItTurnsItOffAgain() async throws {
        try await Self.run { rig in
            rig.set(["icloud": true])
            let devices = await rig.sync.sync(worktree: rig.worktree)
            #expect(rig.sets.map(\.0) == [deviceA])
            #expect(rig.sets.first?.1 == ["icloud": true])
            let off = try #require(rig.entry(deviceA)?.servicesOff)
            #expect(!off.contains("icloud") && !off.contains("icloud.cloudkit"))
            #expect(devices.map(\.udid) == [deviceA])
            // Shut down: its next boot applies it, no reboot.
            #expect(devices.first?.booted == false)
            #expect(devices.first?.rebootPending == false)
            #expect(await !rig.reboots.isPending(deviceA))
            // The non-private one is never set.
            #expect(rig.entry(deviceB)?.servicesOff == nil)

            rig.set([:])
            await rig.sync.sync(worktree: rig.worktree)
            #expect(rig.sets.last?.1 == [:])
            #expect(rig.entry(deviceA)?.servicesOff == SlotsSimServices.defaultOff)
        }
    }

    @Test func anEntryAlreadyRightIsOnlyRead() async throws {
        try await Self.run { rig in
            let devices = await rig.sync.sync(worktree: rig.worktree)
            #expect(rig.sets.isEmpty)
            #expect(rig.sims.requests.contains(.services(udid: deviceA, overrides: nil)))
            #expect(devices.first?.off == SlotsSimServices.defaultOff)
        }
    }

    @Test func driftComesBackFromXcslot() async throws {
        try await Self.run { rig in
            rig.sims.update { $0.serviceDrift = [deviceA: ["com.apple.chronod"]] }
            let devices = await rig.sync.sync(worktree: rig.worktree)
            #expect(devices.first?.unknownLabels == ["com.apple.chronod"])
        }
    }

    @Test func aFailedSetIsKeptOutOfTheRebootsAndTheOthersGoOn() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.sims.update { $0.servicesFailing = [deviceA] }
            rig.set(["icloud": true])
            let devices = await rig.sync.sync(worktree: rig.worktree)
            #expect(devices.first?.rebootPending == false)
            #expect(rig.entry(deviceA)?.servicesOff == SlotsSimServices.defaultOff)
        }
    }

    @Test func anUnknownCheckoutIsLeftAlone() async throws {
        try await Self.run { rig in
            rig.settings.withLock { $0 = [:] }
            #expect(await rig.sync.sync(worktree: rig.worktree).isEmpty)
            await rig.sync.syncAll()
            #expect(!rig.sims.requests.contains { if case .services = $0 { true } else { false } })
        }
    }

    /// A device a run created (`sim ensure --private`) gets the checkout's set at the next look.
    @Test func theNextLookSetsADeviceCreatedSince() async throws {
        try await Self.run { rig in
            rig.set(["siri": true])
            let loop = Task { await rig.sync.run() }
            defer { loop.cancel() }
            #expect(await waitFor { rig.entry(deviceA)?.servicesOff?.contains("siri") == false })
            await rig.clock.waitForSleepers()
            let created = "CCCCCCCC-0000-4000-8000-00000000000C"
            rig.sims.update { $0.sims.append(FakeSimRegistry.sim(created, worktree: rig.worktree, name: "ptr-p-c", servicesOff: SlotsSimServices.defaultOff)) }
            #expect(await staysFalse(for: .milliseconds(100)) { rig.entry(created)?.servicesOff?.contains("siri") == false })
            rig.clock.advance(by: SimulatorServicesSync.interval)
            #expect(await waitFor { rig.entry(created)?.servicesOff?.contains("siri") == false })
        }
    }

    @Test func aLookPushesOnlyStaleCheckouts() async throws {
        try await Self.run { rig in
            await rig.sync.syncAll()
            #expect(!rig.sims.requests.contains { if case .services = $0 { true } else { false } })
            rig.set(["icloud": true])
            await rig.sync.syncAll()
            #expect(rig.sets.map(\.0) == [deviceA])
        }
    }

    // MARK: A checkout's list for new simulators (#1517, ADR 0059)

    /// Every open checkout, simulator or not, once after a start and then only when its list changes.
    @Test func eachOpenCheckoutsListGoesToXcslotOnceAndOnChange() async throws {
        try await Self.run { rig in
            rig.set(["siri": true], for: "/other")
            await rig.sync.syncAll()
            #expect(rig.stores.map(\.0) == ["/other", rig.worktree].sorted())
            #expect(rig.sims.state.withLock { $0.checkoutServices["/other"] } == SlotsSimServices.offList(overrides: ["siri": true]))
            #expect(rig.looks.asked.withLock { $0 }.allSatisfy { $0 == .known }, "the look walks no checkout")
            await rig.sync.syncAll()
            #expect(rig.stores.count == 2)
            rig.set([:], for: "/other")
            await rig.sync.syncAll()
            #expect(rig.stores.count == 3 && rig.stores.last?.1 == [:])
            // Closed, then open again: sent again.
            rig.settings.withLock { $0["/other"] = nil }
            await rig.sync.syncAll()
            rig.set([:], for: "/other")
            await rig.sync.syncAll()
            #expect(rig.stores.count == 4)
        }
    }

    @Test func aFailedStoreIsTriedAgainAtTheNextLookAndDevicesStillFollow() async throws {
        try await Self.run { rig in
            rig.sims.update { $0.storesNoCheckouts = true }
            rig.set(["icloud": true])
            await rig.sync.syncAll()
            #expect(rig.entry(deviceA)?.servicesOff?.contains("icloud") == false, "an older xcslot: the device as before")
            #expect(rig.stores.count == 1 && rig.sims.state.withLock { $0.checkoutServices.isEmpty })
            rig.sims.update { $0.storesNoCheckouts = false }
            await rig.sync.syncAll()
            #expect(rig.sims.state.withLock { $0.checkoutServices[rig.worktree] }?.contains("icloud") == false)
        }
    }

    /// A change that lands while a look is busy with other checkouts isn't undone by what the look read first.
    @Test func aLookNeverPushesSettingsReadBeforeAChange() async throws {
        try await Self.run { rig in
            rig.set(["siri": true])
            rig.set(["health": true], for: "/zzz")
            let (settings, worktree) = (rig.settings, rig.worktree)
            rig.sims.update { state in
                state.onRequest = { request in
                    guard case .checkoutServices("/zzz", _) = request else { return }
                    settings.withLock { $0[worktree] = SimulatorServiceSettings() }
                }
            }
            await rig.sync.syncAll()
            #expect(rig.stores.map(\.0).last == "/zzz")
            #expect(rig.sets.isEmpty && rig.entry(deviceA)?.servicesOff == SlotsSimServices.defaultOff)
        }
    }

    /// A new session's checkout: stored before it returns, from a full scan, even when a session had this path before. The
    /// simulators that session left there follow too.
    @Test func preparingACheckoutStoresItsListFirst() async throws {
        try await Self.run { rig in
            rig.set(["health": true])
            await rig.sync.prepare(worktree: rig.worktree)
            #expect(rig.stores.map(\.0) == [rig.worktree])
            #expect(rig.looks.asked.withLock { $0 } == [.full])
            #expect(rig.sets.map(\.0) == [deviceA])
            #expect(rig.entry(deviceA)?.servicesOff?.contains("health") == false)
            await rig.sync.prepare(worktree: rig.worktree)
            #expect(rig.stores.count == 2 && rig.sets.count == 1)
            await rig.sync.prepare(worktree: "/unknown")
            #expect(rig.stores.count == 2)
        }
    }

    /// xcslot stuck: the session goes on after `prepareLimit`.
    @Test func preparingWaitsOnlySoLong() async throws {
        let gate = Gate()
        try await Self.run(settingsGate: gate) { rig in
            let returned = Mutex(false)
            let preparing = Task {
                await rig.sync.prepare(worktree: rig.worktree)
                returned.withLock { $0 = true }
            }
            #expect(await waitFor { gate.entered == 1 })
            await rig.clock.waitForSleepers()
            #expect(!returned.withLock { $0 })
            rig.clock.advance(by: SimulatorServicesSync.prepareLimit)
            await preparing.value
            #expect(rig.stores.isEmpty)
            gate.open()
            #expect(await waitFor { rig.stores.count == 1 })
        }
    }

    // MARK: Reboot when free

    @Test func aBootedDeviceRebootsOnlyOnceNothingUsesIt() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["storekit": false])
            let devices = await rig.sync.sync(worktree: rig.worktree)
            #expect(devices.first?.booted == true)
            #expect(devices.first?.rebootPending == true)
            // Leased by a test run, held by an agent, streamed, pinned: never.
            for reason in [BootedSimulatorReason.test, .agent, .live, .held, .kept] {
                await rig.look([rig.device(deviceA, reason: reason)])
                #expect(rig.simctl.isBooted(deviceA))
            }
            #expect(!rig.sims.requests.contains { if case .expire = $0 { true } else { false } })
            #expect(await rig.reboots.isPending(deviceA))
            // Released: shut down through xcslot, its file written, booted again.
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.sims.requests.contains(.expire(prefix: nil, delete: .none, shutdown: [deviceA])))
            #expect(rig.simctl.boots == [deviceA])
            #expect(rig.simctl.isBooted(deviceA))
            #expect(await !rig.reboots.isPending(deviceA))
            let requests = rig.sims.requests
            let powerOff = try #require(requests.firstIndex(of: .expire(prefix: nil, delete: .none, shutdown: [deviceA])))
            #expect(requests[powerOff...].contains(.services(udid: deviceA, overrides: nil)))
            // Once only.
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots == [deviceA])
        }
    }

    /// #1363: a change that only turns services on starts them in the booted device: no reboot, even once it's free.
    @Test func turningServicesOnInABootedDeviceStartsThemWithoutAReboot() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["icloud.cloudkit": true])
            let devices = await rig.sync.sync(worktree: rig.worktree)
            let device = try #require(devices.first)
            #expect(device.booted && !device.rebootPending)
            #expect(device.started?.contains("com.apple.cloudd") == true && device.startsAtNextBoot == [])
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots.isEmpty && rig.simctl.isBooted(deviceA))
        }
    }

    /// The config watcher's push may apply the change first: the request's own sync still reports what it started, once.
    @Test func aStartTheWatcherPushedIsReportedByTheNextSync() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["icloud.cloudkit": true])
            await rig.sync.syncAll()
            let device = try #require(await rig.sync.sync(worktree: rig.worktree).first)
            #expect(device.started?.contains("com.apple.cloudd") == true && device.startsAtNextBoot == [] && !device.rebootPending)
            let again = try #require(await rig.sync.sync(worktree: rig.worktree).first)
            #expect(again.started == nil && again.startsAtNextBoot == nil)
        }
    }

    /// Listed shut down, booted by the time xcslot sets its list: xcslot's live start says it's booted, so what didn't start
    /// still reboots when free.
    @Test func aDeviceThatBootsBeforeThePushIsTreatedAsBooted() async throws {
        try await Self.run { rig in
            rig.sims.update { $0.notStartingLive = ["com.apple.cloudd"] }
            let simctl = rig.simctl
            rig.sims.update { $0.onRequest = { if case .services = $0 { simctl.bootOutside(deviceA) } } }
            rig.set(["icloud.cloudkit": true])
            let device = try #require(await rig.sync.sync(worktree: rig.worktree).first)
            #expect(device.booted && device.rebootPending && device.startsAtNextBoot == ["com.apple.cloudd"])
        }
    }

    /// Partial: what didn't load is reported and the device reboots once nothing uses it.
    @Test func aPartialStartIsReportedAndRebootsWhenFree() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.sims.update { $0.notStartingLive = ["com.apple.cksharingmanagementd"] }
            rig.set(["icloud.cloudkit": true])
            let device = try #require(await rig.sync.sync(worktree: rig.worktree).first)
            #expect(device.startsAtNextBoot == ["com.apple.cksharingmanagementd"] && device.rebootPending)
            await rig.look([rig.device(deviceA, reason: .test)])
            #expect(rig.simctl.boots.isEmpty, "never while in use")
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots == [deviceA])
        }
    }

    /// On and off in one change: what went off still needs the reboot (never `bootout` live).
    @Test func aChangeThatAlsoTurnsSomethingOffStillReboots() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["icloud.cloudkit": true, "storekit": false])
            let device = try #require(await rig.sync.sync(worktree: rig.worktree).first)
            #expect(device.started?.isEmpty == false && device.rebootPending)
        }
    }

    /// An xcslot from before #1363 says nothing about live starts: the reboot as before.
    @Test func anOlderXcslotStillReboots() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.sims.update { $0.startsNothingLive = true }
            rig.set(["icloud.cloudkit": true])
            let device = try #require(await rig.sync.sync(worktree: rig.worktree).first)
            #expect(device.started == nil && device.rebootPending)
        }
    }

    /// A device still booting (or whose state xcslot couldn't read) gets no file from xcslot: it waits for a reboot too.
    @Test(arguments: ["Booting", nil] as [String?])
    func aDeviceNotShutDownIsMarked(state: String?) async throws {
        try await Self.run { rig in
            rig.sims.update { $0.liveState = { _ in state } }
            rig.set(["icloud": true])
            let devices = await rig.sync.sync(worktree: rig.worktree)
            #expect(devices.first?.rebootPending == true)
            #expect(await rig.reboots.isPending(deviceA))
        }
    }

    @Test func nothingReachesXcslotAfterStop() async throws {
        try await Self.run { rig in
            rig.set(["icloud": true])
            await rig.sync.stop()
            let before = rig.sims.requests.count
            await rig.sync.syncAll()
            #expect(await rig.sync.sync(worktree: rig.worktree).isEmpty)
            #expect(rig.sims.requests.count == before)
            #expect(rig.entry(deviceA)?.servicesOff == SlotsSimServices.defaultOff)
        }
    }

    /// xcslot failing to write the file after the power-off still boots the device again (never left down).
    @Test func aFailedWriteAfterThePowerOffStillBootsItAgain() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["storekit": false])
            _ = await rig.sync.sync(worktree: rig.worktree)
            rig.sims.update { $0.servicesFailing = [deviceA] }
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots == [deviceA])
            #expect(rig.simctl.isBooted(deviceA))
            #expect(await !rig.reboots.isPending(deviceA))
        }
    }

    @Test func anOutsideDeviceIsNeverRebooted() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            await rig.reboots.mark(deviceA)
            await rig.look([BootedSimulator(udid: deviceA, name: "n", outside: true, reason: .outside)])
            #expect(rig.simctl.boots.isEmpty)
            #expect(rig.simctl.isBooted(deviceA))
        }
    }

    @Test func aDeviceThatWentDownNeedsNoReboot() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["storekit": false])
            await rig.sync.sync(worktree: rig.worktree)
            #expect(await rig.reboots.isPending(deviceA))
            // Not in the inventory's list: shut down meanwhile; its next boot applies the set.
            await rig.look([])
            #expect(await !rig.reboots.isPending(deviceA))
            #expect(rig.simctl.boots.isEmpty)
        }
    }

    // MARK: Boot by udid (#1577)

    /// Turned off while booted, then closed and opened again before the reboot: the file is written before the boot.
    @Test func reopeningADeviceWhoseRebootWasDroppedWritesItsSetFirst() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            rig.set(["icloud.cloudkit": true])
            await rig.sync.sync(worktree: rig.worktree)
            rig.set([:])
            await rig.sync.sync(worktree: rig.worktree)
            #expect(await rig.reboots.isPending(deviceA))
            rig.simctl.shutDown(deviceA)
            await rig.look([])
            #expect(await !rig.reboots.isPending(deviceA))
            let (before, simctl) = (rig.writes.count, rig.simctl)
            let bootedAtWrite = Mutex<[Bool]>([])
            rig.sims.update { state in
                state.onRequest = { request in
                    guard case .services = request else { return }
                    bootedAtWrite.withLock { $0.append(simctl.isBooted(deviceA)) }
                }
            }
            // xcslot knows it by its own spelling.
            try await rig.open(deviceA.lowercased())
            #expect(rig.writes.dropFirst(before) == [deviceA])
            #expect(bootedAtWrite.withLock { $0 } == [false])
            #expect(rig.simctl.boots == [deviceA.lowercased()])
            #expect(rig.entry(deviceA)?.servicesOff == SlotsSimServices.defaultOff)
        }
    }

    @Test func bootingASimulatorThatIsNotPrivateAsksXcslotForNothing() async throws {
        try await Self.run { rig in
            let unregistered = "CCCCCCCC-0000-4000-8000-00000000000C"
            try await rig.open(deviceB)
            try await rig.open(unregistered)
            #expect(rig.writes.isEmpty && rig.sets.isEmpty)
            #expect(rig.simctl.boots == [deviceB, unregistered])
        }
    }

    @Test func aBadUdidNeverReachesXcslot() async throws {
        try await Self.run { rig in
            await #expect(throws: ProtocolError.self) { try await rig.open("--all") }
            #expect(rig.sims.requests.isEmpty && rig.simctl.boots.isEmpty)
        }
    }

    @Test(arguments: [true, false]) func aBootGoesOnWhenXcslotFails(unavailable: Bool) async throws {
        try await Self.run { rig in
            rig.sims.update { state in
                if unavailable { state.unavailable = true } else { state.servicesFailing = [deviceA] }
            }
            try await rig.open(deviceA)
            #expect(rig.simctl.boots == [deviceA])
        }
    }

    /// xcslot stuck: the boot goes on after `bootLimit`.
    @Test func aBootWaitsOnlySoLongForXcslot() async throws {
        let gate = Gate()
        try await Self.run { rig in
            rig.sims.update { $0.servicesGate = gate }
            let opening = Task { try await rig.open(deviceA) }
            #expect(await waitFor { gate.entered == 1 })
            await rig.clock.waitForSleepers()
            #expect(rig.simctl.boots.isEmpty)
            rig.clock.advance(by: SimulatorServicesSync.bootLimit)
            try await opening.value
            #expect(rig.simctl.boots == [deviceA])
            gate.open()
        }
    }

    @Test func aBootAfterStopAsksXcslotForNothing() async throws {
        try await Self.run { rig in
            await rig.sync.stop()
            try await rig.open(deviceA)
            #expect(rig.sims.requests.isEmpty && rig.simctl.boots == [deviceA])
        }
    }

    /// An archive shutting the device down (#1330): it isn't booted again under it.
    @Test func aSuspendedDeviceIsNotRebootedUntilResumed() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            await rig.reboots.mark(deviceA)
            await rig.reboots.suspend([deviceA.lowercased()])
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots.isEmpty)
            #expect(await rig.reboots.isPending(deviceA))
            await rig.reboots.resume([deviceA])
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots == [deviceA])
        }
    }

    /// Two archives of one checkout: the first to finish doesn't free the device for the other.
    @Test func suspensionsAreCounted() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            await rig.reboots.mark(deviceA)
            await rig.reboots.suspend([deviceA])
            await rig.reboots.suspend([deviceA])
            await rig.reboots.resume([deviceA])
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots.isEmpty)
            await rig.reboots.resume([deviceA])
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.boots == [deviceA])
        }
    }

    /// The caller shuts the device down next: a boot still to come would undo that.
    @Test func suspendingWaitsForTheRebootUnderWay() async throws {
        let gate = Gate()
        try await Self.run(booted: [deviceA], bootGate: gate) { rig in
            await rig.reboots.mark(deviceA)
            await rig.reboots.observe([rig.device(deviceA, reason: .idle)])
            #expect(await waitFor { gate.entered == 1 })
            let returned = Mutex(false)
            let suspending = Task {
                await rig.reboots.suspend([deviceA])
                returned.withLock { $0 = true }
            }
            #expect(await staysFalse(for: .milliseconds(100)) { returned.withLock { $0 } })
            gate.open()
            await suspending.value
            #expect(rig.simctl.boots == [deviceA])
        }
    }

    @Test func aHoldTakenSinceTheLookKeepsItUp() async throws {
        try await Self.run(booted: [deviceA]) { rig in
            await rig.reboots.mark(deviceA)
            let params = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: deviceA)
            _ = try await rig.service.attach(params, holder: UUID(), wantsRing: false, startsRing: false)
            await rig.look([rig.device(deviceA, reason: .idle)])
            #expect(rig.simctl.isBooted(deviceA))
            #expect(rig.simctl.boots.isEmpty)
            #expect(await rig.reboots.isPending(deviceA))
        }
    }
}
