import Foundation
@testable import Slots
import SlotsClient
import Testing

/// xcslot's private-simulator expiry (#1019, #1060): the rule `sim list`/`sim expire` judge by, and `expire`'s locking
/// and registry edge cases, run in process over `SimAPICLITests`' fake `xcrun`.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SimAPIExpiryTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let day: TimeInterval = 86_400
    static let retention = 14 * day

    static func entry(name: String? = "ptr-a", registered: Double, used: Double? = nil) -> SimRegistry.Entry {
        SimRegistry.Entry(
            udid: "U", worktree: "/w", registeredAt: now.addingTimeInterval(-registered * day),
            name: name, lastUsed: used.map { now.addingTimeInterval(-$0 * day) })
    }

    static func expired(_ entry: SimRegistry.Entry, state: String? = "Shutdown") -> Bool {
        SimAPI.isExpired(entry, listed: state.map { SimAPI.Listed(state: $0) }, prefix: "ptr-", retention: retention, now: now)
    }

    @Test func theRetentionIsFourteenDaysSinceTheLastUseElseTheRegistration() {
        #expect(Self.expired(Self.entry(registered: 15)))
        #expect(!Self.expired(Self.entry(registered: 13)))
        #expect(!Self.expired(Self.entry(registered: 30, used: 1)), "a recent use outweighs an old registration")
        #expect(Self.expired(Self.entry(registered: 30, used: 20)))
        #expect(Self.expired(Self.entry(registered: 15), state: nil), "unlisted: deleted behind the registry's back")
    }

    @Test(arguments: ["Booted", "Booting", "Shutting Down"]) func anyStateButShutdownKeepsIt(_ state: String) {
        #expect(!Self.expired(Self.entry(registered: 30), state: state))
    }

    @Test(arguments: [nil, "App-test-sim", ""] as [String?]) func onlyPrivateNamesExpire(_ name: String?) {
        #expect(!Self.expired(Self.entry(name: name, registered: 30)))
        #expect(!SimAPI.isPrivate(Self.entry(name: name, registered: 30), prefix: ""), "an empty prefix names nothing")
    }

    // MARK: expire in process

    struct Rig {
        let fixture: SimAPICLITests.Fixture
        var context: SimAPI.Context {
            SimAPI.Context(
                store: fixture.box.store, xcrun: SimAPICLITests.fakeXcrun, defaultPrefix: "ptr-", now: { Date() })
        }

        init() throws {
            fixture = try SimAPICLITests.Fixture(devices: [("OLD", "ptr-a", "Shutdown")])
            try fixture.register("OLD", name: "ptr-a")
        }

        func expire() -> SlotsSimChanges? {
            setenv("FAKE_SIM_DIR", fixture.sims.path, 1)
            return SimAPI.expire(SimAPI.ExpireRequest(delete: .expired), context: context)
        }
    }

    /// The device is gone either way; the next delete drops the entry ("Invalid device").
    @Test func aDeletedSimulatorCountsEvenWhenTheRegistryCannotBeWritten() throws {
        let rig = try Rig()
        let lock = rig.fixture.box.store.root.appending(path: ".sims.lock")
        try? FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        #expect(rig.expire()?.deleted == ["OLD"])
        #expect(try rig.fixture.registry.entries().map(\.udid) == ["OLD"])
    }

    /// As a run does: an ensure lock that can't be opened at all ensures unlocked.
    @Test func anEnsureWhoseLockCannotBeOpenedRunsUnlocked() throws {
        let rig = try Rig()
        try FileManager.default.createDirectory(
            at: rig.fixture.box.store.root.appending(path: SimEnsure.lockName(for: "ptr-x")), withIntermediateDirectories: true)
        setenv("FAKE_SIM_DIR", rig.fixture.sims.path, 1)
        let request = SimAPI.EnsureRequest(target: .named("ptr-x"), type: "iPhone 17")
        let result = SimAPI.ensure(request, worktree: rig.fixture.worktree.path, context: rig.context)
        #expect(result == .success(SlotsSimEnsured(udid: "NEW-UDID", name: "ptr-x", created: true)))
    }

    @Test func aSimulatorWhoseNameLockCannotBeOpenedIsKept() throws {
        let rig = try Rig()
        // A folder where the lock file goes.
        try FileManager.default.createDirectory(
            at: rig.fixture.box.store.root.appending(path: SimEnsure.lockName(for: "ptr-a")), withIntermediateDirectories: true)
        #expect(rig.expire() == SlotsSimChanges(skipped: ["OLD"]))
        #expect(!rig.fixture.calls.contains("simctl delete OLD"))
    }
}
