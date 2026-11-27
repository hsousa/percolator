import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1050: live events and usage probes write the same figures and can differ by a point. Within one window a small drop
/// is that noise; a figure of a window that already ended is stale.
@Suite(.timeLimit(.minutes(1))) struct HostCacheUsageMergeTests {
    static let t0 = HostCacheModelUsageTests.t0
    static let reset = t0.addingTimeInterval(3600)

    static func window(_ utilization: Double, resetsAt: Date? = reset, minutes: Int? = 10_080) -> UsageWindow {
        UsageWindow(utilization: utilization, resetsAt: resetsAt, durationMinutes: minutes)
    }

    /// The weekly figure after recording `first`, then `second` two minutes later.
    private func recorded(_ first: UsageWindow, then second: UsageWindow) async throws -> UsageWindow? {
        let r = try HostCacheModelUsageTests().rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(nil, first, modelWeekly: nil, account: "default", at: Self.t0)
        await r.cache.recordUsage(nil, second, modelWeekly: nil, account: "default", at: Self.t0.addingTimeInterval(120))
        return await r.state.snapshot.usage["default"]?.sevenDay
    }

    @Test(arguments: [0.94, 0.93])
    func aSmallDropInTheSameWindowKeepsTheHigherFigure(lower: Double) async throws {
        // The sources' reset times differ by fractions of a second.
        let second = Self.window(lower, resetsAt: Self.reset.addingTimeInterval(0.472))
        #expect(try await recorded(Self.window(0.95), then: second) == Self.window(0.95))
    }

    @Test(arguments: [0.92, 0.10])
    func aLargerDropApplies(lower: Double) async throws {
        #expect(try await recorded(Self.window(0.95), then: Self.window(lower))?.utilization == lower)
    }

    @Test func aRisePasses() async throws {
        #expect(try await recorded(Self.window(0.94), then: Self.window(0.95))?.utilization == 0.95)
    }

    @Test func theNextWindowAppliesHoweverSmallTheDrop() async throws {
        let next = Self.window(0.94, resetsAt: Self.reset.addingTimeInterval(7 * 86400))
        #expect(try await recorded(Self.window(0.95), then: next) == next)
    }

    @Test func aWindowThatAlreadyEndedIsIgnored() async throws {
        let ended = Self.window(0.99, resetsAt: Self.t0.addingTimeInterval(-60))
        #expect(try await recorded(Self.window(0.10), then: ended) == Self.window(0.10))
    }

    /// A late report of an ended window says nothing about now: the stored figures must not read as just recorded.
    @Test func aReportOfOnlyEndedWindowsKeepsTheRecordTimes() async throws {
        let r = try HostCacheModelUsageTests().rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let models = { (window: UsageWindow) in [ModelUsageWindow(name: "Opus", window: window)] }
        await r.cache.recordUsage(nil, Self.window(0.5), modelWeekly: models(Self.window(0.5)), account: "default", at: Self.t0)
        let ended = Self.window(0.9, resetsAt: Self.t0.addingTimeInterval(-60))
        await r.cache.recordUsage(nil, ended, modelWeekly: models(ended), account: "default", at: Self.t0.addingTimeInterval(120))
        let entry = await r.state.snapshot.usage["default"]
        #expect(entry?.sevenDay == Self.window(0.5))
        #expect(entry?.modelWeekly == models(Self.window(0.5)))
        #expect(entry?.updatedAt == Self.t0)
        #expect(entry?.modelWeeklyUpdatedAt == Self.t0)
    }

    /// Another login under the same key: its window ends earlier but hasn't ended.
    @Test func anEarlierResetStillAheadApplies() async throws {
        let other = Self.window(0.20, resetsAt: Self.reset.addingTimeInterval(-1800))
        #expect(try await recorded(Self.window(0.95), then: other) == other)
    }

    @Test func withoutAResetTimeTheLatestFigureApplies() async throws {
        let second = Self.window(0.94, resetsAt: nil)
        #expect(try await recorded(Self.window(0.95), then: second) == second)
        #expect(try await recorded(Self.window(0.95, resetsAt: nil), then: Self.window(0.94)) == Self.window(0.94))
    }

    @Test func aDifferentWindowLengthApplies() async throws {
        let second = Self.window(0.94, minutes: 300)
        #expect(try await recorded(Self.window(0.95), then: second) == second)
    }

    @Test func theFiveHourAndModelWindowsMergeAlike() async throws {
        let r = try HostCacheModelUsageTests().rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let models = { (utilization: Double) in [ModelUsageWindow(name: "Opus", window: Self.window(utilization))] }
        await r.cache.recordUsage(Self.window(0.5, minutes: 300), nil, modelWeekly: models(0.7), account: "default", at: Self.t0)
        let later = Self.t0.addingTimeInterval(120)
        await r.cache.recordUsage(Self.window(0.49, minutes: 300), nil, modelWeekly: models(0.69), account: "default", at: later)
        let entry = await r.state.snapshot.usage["default"]
        #expect(entry?.fiveHour?.utilization == 0.5)
        #expect(entry?.modelWeekly == models(0.7))
        // Held figures are still confirmed now: the on-demand refresh must not see them as old.
        #expect(entry?.updatedAt == later)
        #expect(entry?.modelWeeklyUpdatedAt == later)
    }
}
