import Foundation
import PercolatorProtocol
import Slots
import Synchronization
import Testing
@testable import PercolatorCore

/// Private simulators untouched for 14 days (#1019, ADR 0027).
@Suite(.timeLimit(.minutes(1))) struct SimulatorExpiryTests {
    static let udid = "AAAAAAAA-0000-4000-8000-000000000001"
    static let other = "BBBBBBBB-0000-4000-8000-000000000002"
    static let now = Date(timeIntervalSince1970: 2_000_000_000)
    static let name = "ptr-p-wt-iPhone 17"

    /// A temp registry, a fake `simctl list` + `delete`, an injected now and the service's holds.
    struct Rig {
        let temp: TempDir
        let runner = SimctlRunner()
        let held = Holds()

        init() throws {
            temp = try TempDir()
            list([(SimulatorExpiryTests.udid, "Shutdown", true), (SimulatorExpiryTests.other, "Shutdown", true)])
        }

        var registry: SimRegistry { SimRegistry(root: temp.url.appending(path: "xcslot", directoryHint: .isDirectory)) }

        func list(_ devices: [(udid: String, state: String, available: Bool)]) {
            let entries = devices.map {
                #"{"udid": "\#($0.udid)", "state": "\#($0.state)", "name": "n", "isAvailable": \#($0.available)}"#
            }.joined(separator: ",")
            runner.replies["--json"] = CommandResult(
                status: 0, stdout: #"{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [\#(entries)]}}"#, stderr: "")
        }

        /// Registered (and last used) `daysAgo` days before now.
        func register(_ udid: String = SimulatorExpiryTests.udid, name: String? = SimulatorExpiryTests.name, daysAgo: Double) throws {
            try registry.register(
                udid: udid, worktree: temp.url.path, name: name, now: SimulatorExpiryTests.now.addingTimeInterval(-daysAgo * 86_400))
        }

        var cleaner: WorktreeArtifactCleaner {
            let registry = registry, held = held
            return WorktreeArtifactCleaner(
                derivedData: { nil }, home: temp.url.appending(path: "home"), sims: { registry }, runner: runner,
                now: { SimulatorExpiryTests.now }, isInUse: { held.contains($0) })
        }

        var deletes: [String] { runner.simctlCalls.filter { $0.dropFirst().first == "delete" }.compactMap(\.last) }
        func registered() throws -> [String] { try registry.entries().map(\.udid).sorted() }

        /// The expired udids `artifacts(of:)` reports for the rig's checkout.
        func reported() async -> [String] {
            let checkout = temp.url.canonicalized.path
            return await cleaner.artifacts(of: [checkout])[checkout]?.simulators.filter(\.isExpired).map(\.udid).sorted() ?? []
        }
    }

    final class Holds: Sendable {
        private let state = Mutex<Set<String>>([])
        func hold(_ udid: String) { state.withLock { _ = $0.insert(udid) } }
        func contains(_ udid: String) -> Bool { state.withLock { $0.contains(udid) } }
    }

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try await body(rig)
    }

    private func expectKept(_ rig: Rig) async throws {
        #expect(await rig.reported().isEmpty)
        #expect(await rig.cleaner.deleteExpiredSimulators(nil).isEmpty)
        #expect(rig.deletes.isEmpty)
        #expect(try rig.registered() == [Self.udid])
    }

    @Test func aFifteenDayOldShutDownSimulatorIsDeletedAndForgotten() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            #expect(await rig.reported() == [Self.udid])
            #expect(rig.deletes.isEmpty, "reporting deletes nothing")
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
            #expect(rig.deletes == [Self.udid])
            #expect(try rig.registered().isEmpty)
        }
    }

    @Test func aThirteenDayOldSimulatorIsKept() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 13)
            try await expectKept(rig)
        }
    }

    @Test(arguments: ["Booted", "Booting", "Shutting Down"]) func anOldSimulatorThatIsNotShutDownIsKept(state: String) async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            rig.list([(Self.udid, state, true)])
            try await expectKept(rig)
        }
    }

    @Test func aHeldSimulatorIsKept() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            rig.held.hold(Self.udid)
            try await expectKept(rig)
        }
    }

    @Test func aSimulatorAnotherDaemonHoldsOrShowsIsKept() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            let use = try #require(try SimUseStore(root: rig.registry.root).share(udid: Self.udid))
            try await expectKept(rig)
            use.release()
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
        }
    }

    @Test func noDaemonCanTakeUpASimulatorWhileItIsBeingDeleted() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            let uses = SimUseStore(root: rig.registry.root)
            let refused = Mutex<Bool?>(nil)
            rig.runner.onSimctl = { arguments in
                guard arguments.contains("delete") else { return }
                refused.withLock { $0 = (try? uses.share(udid: Self.udid)) == nil }
            }
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
            #expect(refused.withLock { $0 } == true)
            #expect(uses.isUsed(udid: Self.udid) == false)
        }
    }

    @Test func aLeasedSimulatorIsKept() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            let devices = Slots.DeviceStore(root: rig.registry.root)
            let claim = DeviceClaim(udid: Self.udid, pid: getpid(), label: "t", project: "p", worktree: "w", since: Self.now)
            guard case let .acquired(lease) = try await devices.acquire(
                udids: [Self.udid], claim: claim, deadline: .now, report: { _ in }) else {
                Issue.record("not leased")
                return
            }
            try await expectKept(rig)
            lease.release()
        }
    }

    /// Entries `sim register` or older writers made have no name; `sim ensure` names a project script's simulator.
    @Test(arguments: [nil, "App-test-sim"] as [String?]) func aSimulatorThatIsNotPrivateIsKept(name: String?) async throws {
        try await withRig { rig in
            try rig.register(name: name, daysAgo: 100)
            try await expectKept(rig)
        }
    }

    @Test func withoutLastUsedTheRegistrationDateCounts() async throws {
        try await withRig { rig in
            let dates = [(Self.udid, 15), (Self.other, 13)].map { udid, days in
                #"{"udid": "\#(udid)", "worktree": "\#(rig.temp.url.path)", "name": "ptr-\#(udid)", "#
                    + #""registeredAt": "\#(Self.now.addingTimeInterval(Double(-days) * 86_400).ISO8601Format())"}"#
            }
            try FileManager.default.createDirectory(at: rig.registry.root, withIntermediateDirectories: true)
            try Data("[\(dates.joined(separator: ","))]".utf8).write(to: rig.registry.root.appending(path: "sims.json"))
            #expect(try rig.registry.entries().map(\.lastUsed) == [nil, nil])
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
            #expect(try rig.registered() == [Self.other])
        }
    }

    @Test func aRecentUseOutweighsAnOldRegistration() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 30)
            try rig.registry.touch(udid: Self.udid, name: Self.name, now: Self.now.addingTimeInterval(-86_400))
            try await expectKept(rig)
        }
    }

    @Test func aFailedDeleteKeepsTheEntry() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            rig.runner.replies[Self.udid] = CommandResult(status: 164, stdout: "", stderr: "Unable to delete: busy")
            #expect(await rig.cleaner.deleteExpiredSimulators(nil).isEmpty)
            #expect(rig.deletes == [Self.udid])
            #expect(try rig.registered() == [Self.udid])
        }
    }

    @Test func aDeviceAlreadyGoneDropsTheEntry() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            rig.list([])
            rig.runner.replies[Self.udid] = CommandResult(status: 164, stdout: "", stderr: "Invalid device: \(Self.udid)")
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
            #expect(try rig.registered().isEmpty)
        }
    }

    @Test func anUnreadableDeviceListDeletesNothing() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            rig.runner.replies["--json"] = CommandResult(status: 1, stdout: "", stderr: "no")
            try await expectKept(rig)
        }
    }

    @Test func onlyTheNamedSimulatorsAreDeleted() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            try rig.register(Self.other, name: "ptr-p-wt-iPad", daysAgo: 15)
            #expect(await rig.cleaner.deleteExpiredSimulators([Self.other]) == [Self.other])
            #expect(try rig.registered() == [Self.udid])
        }
    }

    /// An `xcslot sim ensure` or the daemon's ensure holds the name: the simulator is being used right now.
    @Test func aSimulatorBeingEnsuredIsKept() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            let lock = try rig.registry.tryEnsureLock(name: Self.name)
            #expect(await rig.cleaner.deleteExpiredSimulators(nil).isEmpty)
            #expect(rig.deletes.isEmpty)
            lock?.release()
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
        }
    }

    @Test func aSimulatorWhoseLockCannotBeTakenIsKept() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            // A folder where the lock file goes.
            try FileManager.default.createDirectory(
                at: rig.registry.root.appending(path: SimEnsure.lockName(for: Self.name)), withIntermediateDirectories: true)
            #expect(await rig.cleaner.deleteExpiredSimulators(nil).isEmpty)
            #expect(rig.deletes.isEmpty)
            #expect(try rig.registered() == [Self.udid])
        }
    }

    /// The device is gone either way; the next sweep drops the entry ("Invalid device").
    @Test func aDeletedSimulatorCountsEvenWhenTheRegistryCannotBeWritten() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 15)
            let lock = rig.registry.root.appending(path: ".sims.lock")
            try FileManager.default.removeItem(at: lock)
            try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
            #expect(await rig.cleaner.deleteExpiredSimulators(nil) == [Self.udid])
            #expect(rig.deletes == [Self.udid])
            #expect(try rig.registered() == [Self.udid])
        }
    }

    /// A removed runtime gives no early delete: another Xcode's device lists as unavailable too.
    @Test func anUnavailableSimulatorStillWaitsOutTheRetention() async throws {
        try await withRig { rig in
            try rig.register(daysAgo: 1)
            rig.list([(Self.udid, "Shutdown", false), (Self.other, "Shutdown", true)])
            try await expectKept(rig)
        }
    }
}
