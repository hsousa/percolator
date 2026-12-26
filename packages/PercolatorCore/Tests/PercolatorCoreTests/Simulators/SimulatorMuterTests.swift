import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// Core Audio of a test: processes come and go, mutes are recorded.
final class FakeSimulatorAudio: SimulatorAudio {
    struct Refused: Error {}
    struct State {
        var processes: [AudioProcess] = []
        /// Muted now, by pid; twice for one muted twice.
        var muted: [Int32] = []
        var attempts: [Int32] = []
        var failing: Set<Int32> = []
        var onMute: (@Sendable (Int32) -> Void)?
        /// Core Audio answers with an error.
        var unreadable = false
    }

    private struct Mute: SimulatorMute {
        let audio: FakeSimulatorAudio
        let pid: Int32
        func release() {
            audio.state.withLock { state in
                if let index = state.muted.firstIndex(of: pid) { state.muted.remove(at: index) } else { Issue.record("released \(pid) twice") }
            }
        }
    }

    let state = Mutex(State())
    private let stream = AsyncStream<AudioChange>.makeStream()

    var muted: [Int32] { state.withLock { $0.muted.sorted() } }
    var attempts: [Int32] { state.withLock { $0.attempts } }
    func set(_ pids: Int32...) { state.withLock { $0.processes = pids.map { AudioProcess(object: UInt32($0) + 1000, pid: $0) } } }
    func send(_ change: AudioChange) { stream.continuation.yield(change) }

    func processes() -> [AudioProcess]? { state.withLock { $0.unreadable ? nil : $0.processes } }
    func changes() -> AsyncStream<AudioChange> { stream.stream }
    func mute(_ process: AudioProcess) throws -> any SimulatorMute {
        state.withLock { $0.onMute }?(process.pid)
        try state.withLock { state in
            state.attempts.append(process.pid)
            if state.failing.contains(process.pid) { throw Refused() }
            state.muted.append(process.pid)
        }
        return Mute(audio: self, pid: process.pid)
    }
}

/// `launchd_sim` trees: each device's processes are children of its own `launchd_sim`.
private final class SimProcesses: SimulatorProcessSource {
    let table = Mutex<[Int32: (parent: Int32, name: String, arguments: [String])]>([1: (0, "launchd", [])])

    func launchd(_ pid: Int32, udid: String, set: String = "CoreSimulator/Devices", children: Int32...) {
        table.withLock { table in
            table[pid] = (1, "launchd_sim", ["launchd_sim", "/Users/x/Library/Developer/\(set)/\(udid)/data/var/run/launchd_bootstrap.plist"])
            for child in children { table[child] = (pid, "app", []) }
        }
    }
    func plain(_ pid: Int32) { table.withLock { $0[pid] = (1, "Music", []) } }

    func tree() -> ProcessTree { ProcessTree(parent: table.withLock { $0.mapValues(\.parent) }) }
    func name(of pid: Int32) -> String? { table.withLock { $0[pid]?.name } }
    func arguments(of pid: Int32) -> [String] { table.withLock { $0[pid]?.arguments ?? [] } }
    func usage(of pid: Int32) -> ProcessUsage? { nil }
}

/// Answers nothing until cancelled while it `hangs`.
private final class HungRegistry: SimulatorRegistry {
    let hangs = Mutex(false)
    private let base: FakeSimRegistry
    init(_ base: FakeSimRegistry) { self.base = base }

    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data? {
        guard hangs.withLock({ $0 }) else { return await base.run(request, environment: extra) }
        try? await Task.sleep(for: TestTiming.beyondTheTimeLimit)
        return nil
    }
}

/// #1612: which simulator processes are muted, and until when.
@Suite(.timeLimit(.minutes(1))) struct SimulatorMuterTests {
    private static let owned = "AAAAAAAA-0000-0000-0000-000000000001", outside = "BBBBBBBB-0000-0000-0000-000000000002"
    private static let clone = "CCCCCCCC-0000-0000-0000-000000000003", outsideClone = "DDDDDDDD-0000-0000-0000-000000000004"

    /// pid 11/12 in the owned device, 21 in the person's, 31 in the owned device's clone, 41 in the other's, 50 in none.
    private final class Rig: Sendable {
        let audio = FakeSimulatorAudio()
        let processes = SimProcesses()
        let registry = FakeSimRegistry()
        let clock = ManualClock()
        let mutes = Mutex<[String: Bool]>([:])
        let changes = Mutex(0)
        /// Device names that can't be read now.
        let unnamed = Mutex<Set<String>>([])
        let muter: SimulatorMuter

        init() {
            processes.launchd(10, udid: owned, children: 11, 12)
            processes.launchd(20, udid: outside, children: 21)
            processes.launchd(30, udid: clone, set: "XCTestDevices", children: 31)
            processes.launchd(40, udid: outsideClone, set: "XCTestDevices", children: 41)
            processes.plain(50)
            let names = [owned: "ptr-a", outside: "iPhone 17", clone: "Clone 1 of ptr-a", outsideClone: "Clone 1 of iPhone 17"]
            let box = Box()
            muter = SimulatorMuter(
                audio: audio, processes: processes, registry: registry, clock: clock, deviceName: { folder in
                    let udid = folder.lastPathComponent
                    return box.rig?.unnamed.withLock { $0.contains(udid) } == true ? nil : names[udid]
                },
                settings: { worktrees in box.rig?.mutes.withLock { $0.filter { worktrees.contains($0.key) } } ?? [:] },
                changed: { box.rig?.changes.withLock { $0 += 1 } })
            box.set(self)
        }

        private final class Box: Sendable {
            private struct Weak { weak var rig: Rig? }
            private let value = Mutex(Weak())
            var rig: Rig? { value.withLock { $0.rig } }
            func set(_ rig: Rig) { value.withLock { $0.rig = rig } }
        }

        func lease(_ id: String? = "1-1", leased: Bool? = true, queued: Bool? = nil) {
            registry.update { $0.sims = [
                FakeSimRegistry.sim(owned.lowercased(), name: "ptr-a", state: "Booted", leased: leased, leaseID: id, leaseQueued: queued),
                // Registered, but the person's own: no name.
                FakeSimRegistry.sim(outside, name: nil, state: "Booted", leased: true, leaseID: "9-9"),
            ] }
        }

        func settle() async {
            await muter.readLeases()
            await muter.apply()
        }
    }

    @Test func aRunMutesItsDeviceAndItsClonesOnlyAndTheirSoundReturnsAfterIt() async {
        let rig = Rig()
        rig.audio.set(11, 12, 21, 31, 41, 50)
        rig.lease(nil, leased: false)
        await rig.settle()
        #expect(rig.audio.muted.isEmpty, "no run holds it")
        #expect(await rig.muter.sounds().isEmpty)
        rig.lease()
        await rig.settle()
        #expect(rig.audio.muted == [11, 12, 31])
        #expect(await rig.muter.sounds() == [Self.owned: .muted])
        #expect(rig.changes.withLock { $0 } == 1)
        // Ended, cancelled or crashed: the lease is gone.
        rig.lease(nil, leased: false)
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
        #expect(rig.audio.attempts.count == 3)
    }

    @Test func processesThatComeAndGoDuringTheRunAreFollowed() async {
        let rig = Rig()
        rig.lease()
        rig.audio.set(11)
        await rig.settle()
        rig.audio.set(12)
        await rig.muter.apply()
        #expect(rig.audio.muted == [12])
        // The same pid with a new audio object is another process.
        rig.audio.state.withLock { $0.processes = [AudioProcess(object: 7, pid: 12)] }
        await rig.muter.apply()
        #expect(rig.audio.muted == [12] && rig.audio.attempts == [11, 12, 12])
    }

    /// A run takes its device before its pool slot: nothing runs on it yet.
    @Test func aRunStillInTheQueueMutesNothing() async {
        let rig = Rig()
        rig.audio.set(11, 31)
        rig.lease(queued: true)
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
        #expect(await rig.muter.sounds().isEmpty)
        rig.lease()
        await rig.settle()
        #expect(rig.audio.muted == [11, 31])
    }

    @Test func aFailedCoreAudioReadKeepsEveryMute() async {
        let rig = Rig()
        rig.audio.set(11, 12)
        rig.lease()
        await rig.settle()
        rig.audio.state.withLock { $0.unreadable = true }
        await rig.settle()
        #expect(rig.audio.muted == [11, 12] && rig.audio.attempts.count == 2)
        // The run's end is still seen.
        rig.lease(nil, leased: false)
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
    }

    @Test func aCloneWhoseNameCannotBeReadYetIsAskedAgain() async {
        let rig = Rig()
        rig.unnamed.withLock { $0 = [Self.clone] }
        rig.audio.set(31)
        rig.lease()
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
        rig.unnamed.withLock { $0 = [] }
        await rig.muter.apply()
        #expect(rig.audio.muted == [31])
    }

    @Test func aFailedMuteIsTriedAgainInARunThatFollowsAtOnce() async {
        let rig = Rig()
        rig.lease()
        rig.audio.state.withLock { $0.failing = [11, 31] }
        rig.audio.set(11, 31)
        await rig.settle()
        rig.audio.state.withLock { $0.failing = [] }
        rig.lease("2-2")
        await rig.settle()
        #expect(rig.audio.muted == [11, 31])
    }

    /// A hung xcslot counts as no answer; the person's choice outlives it.
    @Test func aHungRegistryIsGivenUpAndTheChoiceSurvivesIt() async throws {
        let rig = Rig()
        rig.audio.set(11, 31)
        rig.lease()
        await rig.settle()
        try await rig.muter.setSound(udid: Self.owned, on: true)
        let hung = HungRegistry(rig.registry)
        let muter = SimulatorMuter(
            audio: rig.audio, processes: rig.processes, registry: hung, clock: rig.clock, deviceName: { _ in "ptr-a" }, settings: { _ in [:] })
        rig.audio.state.withLock { $0.processes = [] }
        await rig.muter.stop()
        rig.audio.set(11)
        await muter.readLeases()
        #expect(rig.audio.muted == [11])
        try await muter.setSound(udid: Self.owned, on: true)
        #expect(rig.audio.muted.isEmpty)
        hung.hangs.withLock { $0 = true }
        for _ in 0..<SimulatorMuter.maxMisses {
            let read = Task { await muter.readLeases() }
            await rig.clock.waitForSleepers()
            rig.clock.advance(by: SimulatorMuter.readTimeout)
            await read.value
        }
        #expect(await muter.sounds().isEmpty)
        hung.hangs.withLock { $0 = false }
        await muter.readLeases()
        #expect(await muter.sounds() == [Self.owned: .on])
        #expect(rig.audio.muted.isEmpty)
        await muter.stop()
    }

    @Test func aFailingMuteKeepsTheSoundAndIsTriedAgainOnlyInTheNextRun() async {
        let rig = Rig()
        rig.lease()
        rig.audio.state.withLock { $0.failing = [11] }
        rig.audio.set(11, 12)
        await rig.settle()
        await rig.settle()
        #expect(rig.audio.muted == [12] && rig.audio.attempts.filter { $0 == 11 }.count == 1)
        rig.lease(nil, leased: false)
        await rig.settle()
        rig.audio.state.withLock { $0.failing = [] }
        rig.lease("2-2")
        await rig.settle()
        #expect(rig.audio.muted == [11, 12])
    }

    @Test func thePersonsSoundLastsForThatRunAndDoesNotReachTheClones() async throws {
        let rig = Rig()
        rig.audio.set(11, 31)
        rig.lease()
        await rig.settle()
        try await rig.muter.setSound(udid: Self.owned.lowercased(), on: true)
        #expect(rig.audio.muted == [31])
        await rig.settle()
        #expect(await rig.muter.sounds() == [Self.owned: .on])
        // An answer that can't tell keeps it.
        rig.lease(nil, leased: nil)
        await rig.settle()
        #expect(await rig.muter.sounds() == [Self.owned: .on])
        // Off again, then on for a run that is followed at once by the next.
        try await rig.muter.setSound(udid: Self.owned, on: false)
        #expect(rig.audio.muted == [11, 31])
        try await rig.muter.setSound(udid: Self.owned, on: true)
        rig.lease("2-2")
        await rig.settle()
        #expect(rig.audio.muted == [11, 31])
        #expect(await rig.muter.sounds() == [Self.owned: .muted])
    }

    @Test func soundIsRefusedForADeviceNoRunMutes() async {
        let rig = Rig()
        rig.mutes.withLock { $0 = ["/w": false] }
        rig.lease()
        await rig.settle()
        for udid in [Self.owned, Self.outside] {
            await #expect { try await rig.muter.setSound(udid: udid, on: true) } throws: { ($0 as? ProtocolError)?.code == .invalidRequest }
        }
    }

    @Test func theSettingOfTheCheckoutDecidesAlsoMidRun() async {
        let rig = Rig()
        rig.audio.set(11, 31)
        rig.mutes.withLock { $0 = ["/w": false] }
        rig.lease()
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
        #expect(await rig.muter.sounds().isEmpty)
        rig.mutes.withLock { $0 = ["/w": true] }
        await rig.settle()
        #expect(rig.audio.muted == [11, 31])
        rig.mutes.withLock { $0 = ["/w": false] }
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
    }

    @Test func aRegistryThatStopsAnsweringEndsTheMuteAfterAFewReads() async {
        let rig = Rig()
        rig.audio.set(11)
        rig.lease()
        await rig.settle()
        rig.registry.update { $0.unavailable = true }
        for _ in 1..<SimulatorMuter.maxMisses { await rig.settle() }
        #expect(rig.audio.muted == [11])
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
    }

    @Test func stoppingGivesEverySoundBackAndMutesNothingAfter() async {
        let rig = Rig()
        rig.audio.set(11, 31)
        rig.lease()
        await rig.settle()
        await rig.muter.stop()
        #expect(rig.audio.muted.isEmpty)
        await rig.settle()
        #expect(rig.audio.muted.isEmpty)
    }

    @Test func soundTurnedOnWhileTheProcessesAreBeingMutedWins() async throws {
        let rig = Rig()
        rig.audio.set(11, 12)
        rig.lease()
        let chosen = Mutex<Task<Void, any Error>?>(nil)
        rig.audio.state.withLock { $0.onMute = { [muter = rig.muter] _ in
            chosen.withLock { if $0 == nil { $0 = Task { try await muter.setSound(udid: Self.owned, on: true) } } }
        } }
        await rig.settle()
        try await chosen.withLock { $0 }?.value
        #expect(rig.audio.muted.isEmpty)
    }

    /// Running: a new process alone starts the look at the leases, the tick finds a run's end, a restarted audio server
    /// gets every mute again.
    @Test func runningFollowsChangesTicksAndTheAudioServer() async {
        let rig = Rig()
        rig.lease()
        let run = Task { await rig.muter.run() }
        await rig.clock.waitForSleepers()
        #expect(rig.registry.requests.isEmpty, "no simulator plays: xcslot isn't asked")
        rig.audio.set(11)
        rig.audio.send(.processes)
        #expect(await waitFor { rig.audio.muted == [11] })
        rig.audio.send(.restarted)
        #expect(await waitFor { rig.audio.attempts.count == 2 && rig.audio.muted == [11] })
        rig.lease(nil, leased: false)
        rig.clock.advance(by: SimulatorMuter.interval)
        #expect(await waitFor { rig.audio.muted.isEmpty })
        run.cancel()
        await run.value
    }

    @Test func aDeviceFolderIsReadFromTheArgumentsAndItsPlist() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "XCTestDevices/\(Self.clone)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let found = try #require(SimulatorDeviceFolder.find(in: ["launchd_sim", folder.path + "/data/var/run/launchd_bootstrap.plist"]))
        #expect(found.path == folder.path)
        #expect(SimulatorDeviceFolder.name(found) == nil)
        try PropertyListSerialization.data(fromPropertyList: ["name": "Clone 2 of ptr-a"], format: .xml, options: 0)
            .write(to: folder.appending(path: "device.plist"))
        #expect(SimulatorDeviceFolder.name(found) == "Clone 2 of ptr-a")
        #expect(SimulatorDeviceFolder.find(in: ["launchd_sim", "/Devices/not-a-udid/x", ""]) == nil)
    }
}
