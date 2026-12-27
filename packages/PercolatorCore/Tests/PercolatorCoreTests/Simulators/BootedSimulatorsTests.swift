import Darwin
import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

private let mine = "AAAAAAAA-0000-4000-8000-000000000001"
private let other = "BBBBBBBB-0000-4000-8000-000000000002"
private let iPhone = "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"

/// A device list a test edits.
private final class BootedSimctl: SimctlRunning, Sendable {
    struct State {
        /// udid -> `lastBootedAt`.
        var booted: [String: String?] = [:]
        var listFails = false
        var typesFail = false
        var calls: [[String]] = []
        /// Runs inside the next device list.
        var gate: (@Sendable () async -> Void)?
    }

    let state = Mutex(State())

    var calls: [[String]] { state.withLock { $0.calls } }
    func boot(_ udid: String, at: String? = nil) { state.withLock { $0.booted[udid] = .some(at) } }
    func shutdown(_ udid: String) { state.withLock { _ = $0.booted.removeValue(forKey: udid) } }
    func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }

    func run(_ arguments: [String]) async throws -> Data {
        let gate = state.withLock { state in
            defer { state.gate = nil }
            return state.gate
        }
        await gate?()
        return try state.withLock { state in
            state.calls.append(arguments)
            if arguments == ["list", "devicetypes", "-j"] {
                if state.typesFail { throw SimctlError.timedOut }
                return Data(#"{"devicetypes":[{"identifier":"\#(iPhone)","name":"iPhone 17 Pro"}]}"#.utf8)
            }
            if state.listFails { throw SimctlError.timedOut }
            let entries = [mine, other].map { udid in
                let booted = state.booted[udid]
                let at = booted.flatMap { $0 }.map { #","lastBootedAt":"\#($0)""# } ?? ""
                return #"{"udid":"\#(udid)","name":"n-\#(udid.prefix(1))","state":"\#(booted == nil ? "Shutdown" : "Booted")","#
                    + #""deviceTypeIdentifier":"\#(iPhone)"\#(at)}"#
            }.joined(separator: ",")
            return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entries)]}}"#.utf8)
        }
    }
}

/// A process table a test edits.
private final class FakeProcesses: SimulatorProcessSource {
    struct Process {
        var parent: Int32
        var name = "app"
        var arguments: [String] = []
        var footprint: UInt64 = 0
        var cpu: UInt64 = 0
    }

    let table = Mutex<[Int32: Process]>([:])

    func set(_ pid: Int32, _ process: Process) { table.withLock { $0[pid] = process } }
    func remove(_ pid: Int32) { table.withLock { _ = $0.removeValue(forKey: pid) } }
    /// `launchd_sim` of `udid`, as CoreSimulator starts it.
    func launchd(_ pid: Int32, udid: String, footprint: UInt64 = 10, cpu: UInt64 = 0) {
        set(pid, Process(
            parent: 1, name: "launchd_sim",
            arguments: ["launchd_sim", "/Users/x/Library/Developer/CoreSimulator/Devices/\(udid)/data/var/run/launchd_bootstrap.plist"],
            footprint: footprint, cpu: cpu))
    }

    func tree() -> ProcessTree { ProcessTree(parent: table.withLock { $0.mapValues(\.parent) }) }
    func name(of pid: Int32) -> String? { table.withLock { $0[pid]?.name } }
    func arguments(of pid: Int32) -> [String] { table.withLock { $0[pid]?.arguments ?? [] } }
    func usage(of pid: Int32) -> ProcessUsage? {
        table.withLock { $0[pid].map { ProcessUsage(footprintBytes: $0.footprint, cpuNanoseconds: $0.cpu) } }
    }
}

private final class Inputs: Sendable {
    let holds = Mutex<[String: BootedSimulators.Holds]>([:])
    let elsewhere = Mutex<Set<String>>([])
    let sessions = Mutex<(sessions: [Session], projects: [Project])>(([], []))
    let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    let published = Mutex<[[BootedSimulator]]>([])
    let pins = Mutex<[String: SimulatorPins.Pin]>([:])
    /// Each warning with how many lists were published before it.
    let warnings = Mutex<[(report: SimulatorHighCPU, after: Int)]>([])
}

private struct Rig {
    let simctl = BootedSimctl()
    let registry = FakeSimRegistry()
    let processes = FakeProcesses()
    let inputs = Inputs()
    let clock = ManualClock()
    let booted: BootedSimulators

    init() {
        let inputs = inputs
        booted = BootedSimulators(
            simctl: simctl, registry: registry,
            context: BootedSimulators.Context(
                holds: { inputs.holds.withLock { $0 } },
                usedByAnotherDaemon: { udid in inputs.elsewhere.withLock { $0.contains(udid) } },
                sessions: { inputs.sessions.withLock { $0 } },
                pins: { inputs.pins.withLock { $0 } }),
            processes: processes, clock: clock, now: { inputs.date.withLock { $0 } }, cores: 8,
            warn: { report in
                let after = inputs.published.withLock { $0.count }
                inputs.warnings.withLock { $0.append((report, after)) }
            },
            publish: { list in inputs.published.withLock { $0.append(list) } })
    }

    var date: Date { inputs.date.withLock { $0 } }
    var last: [BootedSimulator] { inputs.published.withLock { $0.last ?? [] } }
    var publishes: Int { inputs.published.withLock { $0.count } }

    func device(_ udid: String = mine) -> BootedSimulator? { last.first { $0.udid == udid } }

    /// One 5 s tick.
    func tick() async {
        clock.advance(by: BootedSimulators.interval)
        inputs.date.withLock { $0 += 5 }
        await booted.refresh(sample: true)
    }

    var warnings: [(report: SimulatorHighCPU, after: Int)] { inputs.warnings.withLock { $0 } }

    /// `seconds` of ticks in which process 100 (`mine`'s) keeps `cores` busy.
    func busy(cores: UInt64, seconds: Int) async {
        for _ in 0..<(seconds / 5) {
            processes.table.withLock { $0[100]?.cpu += cores * 5_000_000_000 }
            await tick()
        }
    }

    func register(_ udid: String = mine, worktree: String = "/w/wt-02", name: String? = "ptr-a", leased: Bool? = false) {
        registry.update { $0.sims.append(FakeSimRegistry.sim(udid, worktree: worktree, name: name, state: "Booted", leased: leased)) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct BootedSimulatorsTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var testDescription: String
        var holds = BootedSimulators.Holds()
        var leased: Bool? = false
        var elsewhere = false
        var name: String? = "ptr-a"
        var registered = true
        var pinned = false
        var expected: BootedSimulatorReason
    }

    @Test(arguments: [
        Case(testDescription: "a client wins", holds: .init(client: true, tool: true, other: true), leased: true, expected: .live),
        Case(testDescription: "a lease beats an agent", holds: .init(tool: true, other: true), leased: true, expected: .test),
        Case(testDescription: "an agent beats other holds", holds: .init(tool: true, other: true), expected: .agent),
        Case(testDescription: "another hold", holds: .init(other: true), expected: .held),
        Case(testDescription: "another daemon", elsewhere: true, expected: .held),
        Case(testDescription: "a lease that can't be probed", leased: nil, expected: .held),
        Case(testDescription: "owned and unused", expected: .idle),
        Case(testDescription: "registered without a name", name: nil, expected: .outside),
        Case(testDescription: "leased without a name", leased: true, name: nil, expected: .test),
        Case(testDescription: "unregistered", registered: false, expected: .outside),
        Case(testDescription: "unregistered but streamed", holds: .init(client: true), registered: false, expected: .live),
        Case(testDescription: "a pin on an unused one", pinned: true, expected: .kept),
        Case(testDescription: "a pin on an outside one", registered: false, pinned: true, expected: .kept),
        Case(testDescription: "a client beats a pin", holds: .init(client: true), pinned: true, expected: .live),
        Case(testDescription: "a lease beats a pin", leased: true, pinned: true, expected: .test),
        Case(testDescription: "an agent beats a pin", holds: .init(tool: true), pinned: true, expected: .agent),
        Case(testDescription: "a hold beats a pin", holds: .init(other: true), pinned: true, expected: .held),
    ])
    func reasonPrecedence(_ test: Case) async {
        let rig = Rig()
        rig.simctl.boot(mine)
        if test.registered { rig.register(name: test.name, leased: test.leased) }
        rig.inputs.holds.withLock { $0[mine] = test.holds }
        if test.elsewhere { rig.inputs.elsewhere.withLock { _ = $0.insert(mine) } }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let until = rig.date.addingTimeInterval(1800)
        if test.pinned { rig.inputs.pins.withLock { $0[mine.uppercased()] = SimulatorPins.Pin(keptUntil: until, bySessionID: session) } }
        await rig.booted.refresh(sample: false)
        #expect(rig.device()?.reason == test.expected)
        // Filled whenever a pin is in force, whatever the reason.
        #expect(rig.device()?.keptUntil == (test.pinned ? until : nil))
        #expect(rig.device()?.keptBySessionID == (test.pinned ? session : nil))
        #expect(rig.device()?.outside == !(test.registered && test.name != nil))
    }

    @Test func describesOnlyBootedDevices() async {
        let rig = Rig()
        rig.simctl.boot(mine, at: "2027-01-15T07:00:00Z")
        rig.register(worktree: "/w/wt-02")
        await rig.booted.refresh(sample: false)
        #expect(rig.last.map(\.udid) == [mine])
        let device = rig.device()
        #expect(device?.name == "n-A")
        #expect(device?.deviceType == "iPhone 17 Pro")
        #expect(device?.runtime == "iOS 27.0")
        #expect(device?.checkout == "wt-02")
        #expect(device?.bootedAt == (try? Date("2027-01-15T07:00:00Z", strategy: .iso8601)))
        #expect(device?.lastUsedAt == device?.bootedAt)
        // The registry lists once per look, without `simctl`; the type names are asked once.
        await rig.booted.refresh(sample: false)
        #expect(rig.registry.requests == [.list(registryOnly: true), .list(registryOnly: true)])
        #expect(rig.simctl.calls.filter { $0 == ["list", "devicetypes", "-j"] }.count == 1)
    }

    @Test func aDeviceTypeSimctlDoesNotNameReadsFromItsIdentifier() async {
        let rig = Rig()
        rig.simctl.update { $0.typesFail = true }
        rig.simctl.boot(mine)
        await rig.booted.refresh(sample: false)
        #expect(rig.device()?.deviceType == "iPhone 17 Pro")
    }

    @Test func nothingBootedPublishesAnEmptyListWithoutAskingTheRegistry() async {
        let rig = Rig()
        await rig.booted.refresh(sample: true)
        #expect(rig.publishes == 1)
        #expect(rig.last.isEmpty)
        #expect(rig.registry.requests.isEmpty)
    }

    @Test func anUnreadableRegistryMakesEveryDeviceOutside() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.simctl.boot(other)
        rig.register()
        rig.registry.update { $0.unavailable = true }
        await rig.booted.refresh(sample: false)
        #expect(rig.last.map(\.outside) == [true, true])
        #expect(rig.last.map(\.reason) == [.outside, .outside])
        #expect(rig.last.allSatisfy { $0.sessionID == nil && $0.checkout == nil })
    }

    @Test func aFailedDeviceListChangesNothing() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        await rig.booted.refresh(sample: false)
        rig.simctl.update { $0.listFails = true }
        await rig.booted.refresh(sample: false)
        #expect(rig.publishes == 1)
    }

    @Test func theOwnerIsTheMostRecentlyActiveUnarchivedSessionOfTheCheckout() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.resolvingSymlinksInPath().path
        let host = HostID(rawValue: "h")
        let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: root, isGitRepository: false)
        func session(_ id: String, at: TimeInterval, status: SessionStatus = .idle) -> Session {
            Session(
                id: SessionID(host: host, local: id), projectID: project.id, name: id, workspace: .root, status: status,
                agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: at))
        }
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.simctl.boot(other)
        let checkout = CheckoutEnvironment.checkout(session: session("a", at: 1), project: project).worktree
        rig.register(mine, worktree: checkout)
        rig.register(other, worktree: "/nobody/wt-9")
        rig.inputs.sessions.withLock {
            $0 = ([session("a", at: 1), session("b", at: 5), session("c", at: 9, status: .archived)], [project])
        }
        await rig.booted.refresh(sample: false)
        #expect(rig.device(mine)?.sessionID == SessionID(host: host, local: "b"))
        // Owned all the same.
        #expect(rig.device(other)?.outside == false)
        #expect(rig.device(other)?.sessionID == nil)
        #expect(rig.device(other)?.checkout == "wt-9")
        // #1634: the project's workspace, however recently active, only when no other session is there.
        var opened = project
        opened.workspaceSessionID = SessionID(host: host, local: "b")
        rig.inputs.sessions.withLock { $0.projects = [opened] }
        await rig.booted.refresh(sample: false)
        #expect(rig.device(mine)?.sessionID == SessionID(host: host, local: "a"))
        rig.inputs.sessions.withLock { $0.sessions = [session("b", at: 5)] }
        await rig.booted.refresh(sample: false)
        #expect(rig.device(mine)?.sessionID == SessionID(host: host, local: "b"))
    }

    @Test func lastUsedFollowsUseAndStopsWhenIdle() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.register()
        let start = rig.date
        await rig.booted.refresh(sample: true)
        // No boot time known: first seen.
        #expect(rig.device()?.lastUsedAt == start)
        await rig.tick()
        #expect(rig.device()?.lastUsedAt == start)
        rig.inputs.holds.withLock { $0[mine] = .init(client: true) }
        await rig.tick()
        let used = rig.date
        #expect(rig.device()?.lastUsedAt == used)
        rig.inputs.holds.withLock { $0 = [:] }
        await rig.tick()
        #expect(rig.device()?.lastUsedAt == used)
        // Shut down and booted again: forgotten.
        rig.simctl.shutdown(mine)
        await rig.tick()
        rig.simctl.boot(mine)
        await rig.tick()
        #expect(rig.device()?.lastUsedAt == rig.date)
    }

    /// #1573: an outside device at 5 of 8 cores.
    @Test func aSimulatorThatStaysBusyWarnsOnceAndShowsSinceWhen() async throws {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        let start = rig.date
        await rig.busy(cores: 5, seconds: 115)
        #expect(rig.device()?.highCPUSince == nil)
        #expect(rig.warnings.isEmpty)
        await rig.busy(cores: 5, seconds: 5)
        #expect(rig.device()?.highCPUSince == start)
        let warning = try #require(rig.warnings.first)
        #expect(warning.report == SimulatorHighCPU(simulator: try #require(rig.device()), cores: 8))
        #expect(warning.report.simulator.outside)
        #expect(warning.report.simulator.cpuPercent == 500)
        #expect(warning.after == rig.publishes, "after the list that shows it")
        // A look without a sample keeps it; more of the same says nothing new.
        await rig.booted.refresh(sample: false)
        #expect(rig.device()?.highCPUSince == start)
        await rig.busy(cores: 5, seconds: 60)
        #expect(rig.warnings.count == 1)
        await rig.busy(cores: 0, seconds: 30)
        #expect(rig.device()?.highCPUSince == nil)
        #expect(rig.warnings.count == 1)
    }

    @Test func shuttingDownOrBootingAgainEndsTheEpisode() async {
        let rig = Rig()
        rig.simctl.boot(mine, at: "2027-01-01T00:00:00Z")
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        await rig.busy(cores: 8, seconds: 120)
        #expect(rig.warnings.count == 1)
        // Booted again between two looks: the new run starts from nothing.
        rig.simctl.boot(mine, at: "2027-01-02T00:00:00Z")
        await rig.busy(cores: 8, seconds: 5)
        #expect(rig.device()?.highCPUSince == nil)
        await rig.busy(cores: 8, seconds: 115)
        #expect(rig.warnings.count == 1)
        await rig.busy(cores: 8, seconds: 5)
        #expect(rig.warnings.count == 2)
        rig.simctl.shutdown(mine)
        await rig.tick()
        rig.simctl.boot(mine, at: "2027-01-02T00:00:00Z")
        await rig.tick()
        #expect(rig.device()?.highCPUSince == nil)
    }

    /// The process table read nothing for one sample: no evidence of calm.
    @Test func aMissedSampleNeitherEndsNorRestartsAnEpisode() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        await rig.busy(cores: 8, seconds: 120)
        rig.processes.remove(100)
        await rig.tick()
        #expect(rig.device()?.cpuPercent == nil)
        #expect(rig.device()?.highCPUSince != nil)
        rig.processes.launchd(100, udid: mine)
        await rig.tick()
        await rig.busy(cores: 8, seconds: 130)
        #expect(rig.warnings.count == 1)
    }

    @Test func eachDeviceHasItsOwnEpisode() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.simctl.boot(other)
        rig.processes.launchd(100, udid: mine)
        rig.processes.launchd(200, udid: other)
        await rig.booted.refresh(sample: true)
        await rig.busy(cores: 5, seconds: 120)
        #expect(rig.warnings.map(\.report.simulator.udid) == [mine])
        #expect(rig.device(other)?.highCPUSince == nil)
    }

    /// A pin is not a use (#1306): the eviction orders pinned devices by their real last use.
    @Test func aPinDoesNotMoveTheLastUse() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.register()
        let start = rig.date
        await rig.booted.refresh(sample: true)
        rig.inputs.pins.withLock { $0[mine.uppercased()] = SimulatorPins.Pin(keptUntil: start.addingTimeInterval(1800), bySessionID: nil) }
        await rig.tick()
        #expect(rig.device()?.reason == .kept)
        #expect(rig.device()?.keptBySessionID == nil, "the person's")
        #expect(rig.device()?.lastUsedAt == start)
    }

    /// A first look that samples too (every `run`) still dates an unused device's last use from its boot.
    @Test func aFirstSampledLookStartsFromTheBootTime() async {
        let rig = Rig()
        rig.simctl.boot(mine, at: "2027-01-01T00:00:00Z")
        rig.register()
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        #expect(rig.device()?.lastUsedAt == rig.device()?.bootedAt)
        #expect(rig.device()?.footprintBytes == 10)
        // Booted again, found by a sampled look: that look's figures are the new run's.
        rig.simctl.boot(mine, at: "2027-01-02T00:00:00Z")
        await rig.tick()
        #expect(rig.device()?.lastUsedAt == rig.device()?.bootedAt)
        #expect(rig.device()?.footprintBytes == 10)
    }

    @Test func aNewBootTimeForgetsTheEarlierRun() async {
        let rig = Rig()
        rig.simctl.boot(mine, at: "2027-01-01T00:00:00Z")
        rig.register()
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        await rig.tick()
        #expect(await rig.booted.samples(udid: mine).count == 1)
        rig.simctl.boot(mine, at: "2027-01-02T00:00:00Z")
        await rig.booted.refresh(sample: false)
        #expect(await rig.booted.samples(udid: mine).isEmpty)
        #expect(rig.device()?.lastUsedAt == rig.device()?.bootedAt)
    }

    @Test func sumsTheDevicesProcessTree() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.processes.launchd(100, udid: mine, footprint: 10)
        rig.processes.set(101, .init(parent: 100, footprint: 20))
        rig.processes.set(102, .init(parent: 101, footprint: 30, cpu: 1_000_000_000))
        // Another device's tree and an unrelated process stay out.
        rig.processes.launchd(200, udid: other, footprint: 1000)
        rig.processes.set(300, .init(parent: 1, footprint: 5000))
        await rig.booted.refresh(sample: true)
        #expect(rig.device()?.footprintBytes == 60)
        #expect(rig.device()?.processes == 3)
        // No interval to measure over yet.
        #expect(rig.device()?.cpuPercent == nil)
        #expect(await rig.booted.samples(udid: mine).isEmpty)

        // 2.5 s of the 5 s from a running process, 2.5 s from one born meanwhile: one core's worth.
        rig.processes.set(102, .init(parent: 101, footprint: 30, cpu: 3_500_000_000))
        rig.processes.set(103, .init(parent: 100, footprint: 40, cpu: 2_500_000_000))
        await rig.tick()
        #expect(rig.device()?.cpuPercent == 100)
        #expect(rig.device()?.footprintBytes == 100)
        let sample = SlotTimelineSample(at: rig.date, cpuPercent: 100, footprintBytes: 100, processes: 4)
        #expect(await rig.booted.samples(udid: mine.lowercased()) == [sample])

        // A process that exited takes nothing away.
        rig.processes.remove(103)
        await rig.tick()
        #expect(rig.device()?.cpuPercent == 0)
    }

    @Test func aDeviceWithoutLaunchdSimHasNoFigures() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        rig.processes.remove(100)
        await rig.tick()
        #expect(rig.device()?.footprintBytes == nil)
        #expect(rig.device()?.processes == nil)
    }

    @Test func aLookWithoutASampleKeepsTheLastFigures() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.processes.launchd(100, udid: mine, footprint: 7)
        await rig.booted.refresh(sample: true)
        rig.processes.launchd(100, udid: mine, footprint: 9)
        await rig.booted.refresh(sample: false)
        #expect(rig.device()?.footprintBytes == 7)
    }

    @Test func theRingKeepsFifteenMinutesAndGoesWithTheDevice() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        rig.processes.launchd(100, udid: mine)
        await rig.booted.refresh(sample: true)
        let first = rig.date
        for _ in 0..<(BootedSimulators.maxSamples + 2) { await rig.tick() }
        let samples = await rig.booted.samples(udid: mine)
        #expect(samples.count == 180)
        #expect(samples.first?.at == first + 15)
        #expect(samples.last?.at == rig.date)
        rig.simctl.shutdown(mine)
        await rig.booted.refresh(sample: false)
        #expect(await rig.booted.samples(udid: mine).isEmpty)
        #expect(await rig.booted.samples(udid: "nope").isEmpty)
    }

    @Test func callsDuringALookShareTheNextOne() async {
        let rig = Rig()
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        rig.simctl.update { state in
            state.gate = {
                enter.yield()
                for await _ in released { break }
            }
        }
        let booted = rig.booted
        let first = Task { await booted.refresh(sample: false) }
        for await _ in entered { break }
        let others = (0..<3).map { _ in Task { await booted.refresh(sample: false) } }
        #expect(await waitFor { await booted.joined == 3 })
        release.yield()
        await first.value
        for task in others { await task.value }
        // The look under way, then one for all three.
        #expect(rig.publishes == 2)
    }

    @Test func stopWaitsForTheLookUnderWayAndEndsTheInventory() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        rig.simctl.update { state in
            state.gate = {
                enter.yield()
                // The gate ignores cancellation, like a `simctl` that has not died yet.
                await Task { for await _ in released { break } }.value
            }
        }
        let booted = rig.booted
        let first = Task { await booted.refresh(sample: false) }
        for await _ in entered { break }
        let stopping = Task { await booted.stop() }
        #expect(await waitFor { await booted.isStopped })
        release.yield()
        await stopping.value
        await first.value
        await booted.refresh(sample: true)
        #expect(rig.publishes == 0)
        #expect(rig.simctl.calls.filter { $0 == ["list", "devices", "-j"] }.count == 1)
    }

    @Test func onlyADebugDaemonCanBeKeptOffTheDevices() {
        let off = ["PERCOLATOR_BOOTED_SIMULATORS": "0"]
        #expect(BootedSimulatorsSwitch.isEnabled(environment: off, debug: false))
        #expect(!BootedSimulatorsSwitch.isEnabled(environment: off, debug: true))
        #expect(BootedSimulatorsSwitch.isEnabled(environment: [:], debug: true))
    }

    @Test func runSamplesEveryIntervalAndNudgeLooksOnlyWhileRunning() async {
        let rig = Rig()
        rig.simctl.boot(mine)
        await rig.booted.nudge()
        #expect(rig.publishes == 0)
        let booted = rig.booted
        let running = Task { await booted.run() }
        await rig.clock.waitForSleepers()
        #expect(rig.publishes == 1)
        await rig.booted.nudge()
        #expect(rig.publishes == 2)
        rig.clock.advance(by: BootedSimulators.interval)
        await rig.clock.waitForSleepers()
        #expect(rig.publishes == 3)
        running.cancel()
        await running.value
        await rig.booted.nudge()
        #expect(rig.publishes == 3)
    }
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorProcessTreeTests {
    @Test func descendantsEndAtACycle() {
        let tree = ProcessTree(parent: [2: 1, 3: 2, 4: 3, 5: 1, 6: 7, 7: 6])
        #expect(Set(ProcessTree.descendants(of: 2, in: tree.children())) == [3, 4])
        #expect(ProcessTree.descendants(of: 6, in: tree.children()) == [7])
        #expect(ProcessTree.descendants(of: 99, in: tree.children()).isEmpty)
    }

    @Test func theLiveSourceReadsThisProcess() throws {
        let source = LiveSimulatorProcesses()
        let pid = getpid()
        #expect(source.tree().parent[pid] != nil)
        #expect(source.name(of: pid)?.isEmpty == false)
        #expect(source.arguments(of: pid).first == CommandLine.arguments.first)
        let usage = try #require(source.usage(of: pid))
        #expect(usage.footprintBytes > 0)
        #expect(usage.cpuNanoseconds > 0)
        #expect(source.usage(of: -1) == nil)
    }
}
