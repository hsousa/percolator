import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct SidebarFooterModelTests {
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true, usageWindows: true)
    static let codex = ProviderInfo(id: "codex", displayName: "Codex", available: true, usageWindows: false)

    @Test func noUsageGivesASystemRowPerProviderWithoutWindows() {
        let rows = SidebarFooterModel.rows(accounts: [], usage: [:], providers: [Self.claude, Self.codex], now: Date())
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { !$0.hasWindows })
        #expect(rows.map(\.providerName) == ["Claude", "Codex"])
    }

    @Test func daemonSystemAccountsAreNotShownTwice() {
        let accounts = [
            Account(id: "default", provider: "claude", label: "System", needsReauth: false, createdAt: Date(timeIntervalSince1970: 0)),
            Account(id: "default:codex", provider: "codex", label: "System", needsReauth: false, createdAt: Date(timeIntervalSince1970: 0)),
            Account(id: "plex", provider: "claude", label: "Plex", needsReauth: false, createdAt: Date(timeIntervalSince1970: 5))
        ]
        let rows = SidebarFooterModel.rows(accounts: accounts, usage: [:], providers: [Self.claude, Self.codex], now: Date())
        #expect(rows.map(\.id) == ["default", "plex", "default:codex"])
    }

    @Test func noProvidersHidesTheProvidersCard() {
        #expect(!SidebarFooterModel.showsProviders(rows: []))
        let rows = SidebarFooterModel.rows(accounts: [], usage: [:], providers: [Self.claude], now: Date())
        #expect(SidebarFooterModel.showsProviders(rows: rows))
    }

    @Test func providersWithoutUsageGiveDashRows() {
        let rows = SidebarFooterModel.rows(accounts: [], usage: [:], providers: [Self.claude, Self.codex], now: Date())
        #expect(rows.allSatisfy { $0.fiveHour == nil })
    }

    @Test func threePoolsShowTheQueueCardAndAnIdleSummary() {
        let pools = [SlotPool(name: "xcode", budget: 2, used: 1), SlotPool(name: "vm", budget: 2, used: 0), SlotPool(name: "android", budget: 1, used: 0)]
        let snapshot = SlotSnapshot(revision: 1, pools: pools, jobs: [])
        #expect(SidebarFooterModel.showsQueue(snapshot))
        #expect(snapshot.pools.map(\.name) == ["xcode", "vm", "android"])
        #expect(SlotQueueSummary(snapshot: snapshot).line == nil)
    }

    @Test func runningAndWaitingJobsGiveTheSummaryLine() {
        let jobs = [
            SlotJobFixture.job(1, .running), SlotJobFixture.job(2, .waiting), SlotJobFixture.job(3, .waiting)
        ]
        let snapshot = SlotSnapshot(revision: 1, pools: [SlotPool(name: "xcode", budget: 2, used: 1)], jobs: jobs)
        #expect(SlotQueueSummary(snapshot: snapshot).line == "1 running · 2 waiting")
    }

    @Test func eachHostsQueueGetsItsOwnViewIdentity() {
        let a = SlotQueue(source: { nil })
        let b = SlotQueue(source: { nil })
        #expect(SidebarFooterModel.queueIdentity(a) == SidebarFooterModel.queueIdentity(a))
        #expect(SidebarFooterModel.queueIdentity(a) != SidebarFooterModel.queueIdentity(b))
    }

    @Test func noPoolsHideTheQueueCard() {
        #expect(!SidebarFooterModel.showsQueue(.empty))
        let snapshot = SlotSnapshot(revision: 1, pools: [SlotPool(name: "xcode", budget: 1, used: 0)], jobs: [])
        #expect(SidebarFooterModel.showsQueue(snapshot))
    }

    @Test func theFooterGoesWithItsLastCard() {
        #expect(SidebarFooterModel.isShown(cards: true, providers: true, queue: false))
        #expect(SidebarFooterModel.isShown(cards: true, providers: false, queue: true))
        #expect(!SidebarFooterModel.isShown(cards: true, providers: false, queue: false))
        #expect(!SidebarFooterModel.isShown(cards: false, providers: true, queue: true))
    }

    @Test func aConnectedHostShowsCardsAndAReplacedOneNone() {
        #expect(SidebarFooterModel.showsCards(replacesContent: false))
        #expect(!SidebarFooterModel.showsCards(replacesContent: true))
    }
}
