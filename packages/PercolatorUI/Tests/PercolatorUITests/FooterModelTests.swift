import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct FooterModelTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true, usageWindows: true, icon: "claude")
    static let codex = ProviderInfo(id: .codex, displayName: "Codex", available: true, usageWindows: true, icon: "codex")

    static func account(_ id: String, provider: String = "claude", label: String, created: TimeInterval = 0, reauth: Bool = false) -> Account {
        Account(id: id, provider: provider, label: label, needsReauth: reauth, createdAt: Date(timeIntervalSince1970: created))
    }

    static func usage(
        five: Double? = nil, resetsIn: TimeInterval = 3600, seven: Double? = nil, sevenResetsIn: TimeInterval = 3 * 86_400,
        plan: String? = nil
    ) -> AccountUsage {
        AccountUsage(
            fiveHour: five.map { UsageWindow(utilization: $0, resetsAt: now.addingTimeInterval(resetsIn)) },
            sevenDay: seven.map { UsageWindow(utilization: $0, resetsAt: now.addingTimeInterval(sevenResetsIn)) },
            updatedAt: now.addingTimeInterval(-120), plan: plan)
    }

    static func rows(
        _ accounts: [Account] = [], usage: [AccountID: AccountUsage] = [:], providers: [ProviderInfo] = [claude]
    ) -> [FooterAccountRow] {
        FooterAccounts.rows(
            accounts: accounts, usage: usage, providers: providers, now: now, locale: Locale(identifier: "en_US"),
            timeZone: TimeZone(identifier: "UTC")!)
    }

    static func modelUsage(_ models: [ModelUsageWindow]?, five: Double? = nil) -> AccountUsage {
        AccountUsage(
            fiveHour: five.map { UsageWindow(utilization: $0, resetsAt: now.addingTimeInterval(3600)) },
            updatedAt: now.addingTimeInterval(-120), modelWeekly: models)
    }

    static func model(_ name: String, _ utilization: Double, resetsIn: TimeInterval? = 86_400, minutes: Int? = nil) -> ModelUsageWindow {
        ModelUsageWindow(
            name: name,
            window: UsageWindow(utilization: utilization, resetsAt: resetsIn.map { now.addingTimeInterval($0) }, durationMinutes: minutes))
    }

    @Test func modelWeeklyMapsInOrderTitledByModelName() throws {
        let usage = Self.modelUsage([Self.model("Sonnet", 0.4), Self.model("Opus", 0.9, minutes: 300)], five: 0.1)
        let row = try #require(Self.rows(usage: ["default": usage]).first)
        #expect(row.modelWeekly.map(\.title) == ["Sonnet", "Opus"])
        #expect(row.modelWeekly.map(\.fraction) == [0.4, 0.9])
        #expect(row.modelWeekly[0].percentText == "40%")
        #expect(row.modelWeekly[0].resetText.hasPrefix("Resets"))
        #expect(row.modelWeekly[0].accessibilityLabel.hasPrefix("Sonnet"))
    }

    @Test func nilAndEmptyModelWeeklyGiveNoModelRows() throws {
        for models in [nil, []] as [[ModelUsageWindow]?] {
            let row = try #require(Self.rows(usage: ["default": Self.modelUsage(models, five: 0.2)]).first)
            #expect(row.modelWeekly.isEmpty)
            #expect(row.hasWindows)
        }
        let none = try #require(Self.rows(usage: ["default": Self.modelUsage([])]).first)
        #expect(!none.hasWindows)
    }

    @Test func onlyModelWeeklyStillHasWindows() throws {
        let row = try #require(Self.rows(usage: ["default": Self.modelUsage([Self.model("Sonnet", 0.3)])]).first)
        #expect(row.fiveHour == nil && row.sevenDay == nil)
        #expect(row.hasWindows)
    }

    @Test func modelWindowPastResetRendersLikeOtherWindows() throws {
        let row = try #require(Self.rows(usage: ["default": Self.modelUsage([Self.model("Sonnet", 0.8, resetsIn: -60)])]).first)
        #expect(row.modelWeekly[0].isPastReset)
        #expect(row.modelWeekly[0].percentText == StatusBarModel.dash)
        #expect(row.modelWeekly[0].level == .normal)
    }

    @Test func modelWeeklyWithoutResetTimeHasNoElapsed() throws {
        let row = try #require(Self.rows(usage: ["default": Self.modelUsage([Self.model("Sonnet", 0.3, resetsIn: nil)])]).first)
        #expect(row.modelWeekly[0].elapsed == nil && row.modelWeekly[0].resetText.isEmpty && !row.modelWeekly[0].isPastReset)
    }

    @Test func modelWeeklyOfAnUnknownAccountIsIgnored() {
        let rows = Self.rows(usage: ["ghost": Self.modelUsage([Self.model("Sonnet", 0.3)])])
        #expect(rows.count == 1 && rows[0].modelWeekly.isEmpty && !rows[0].hasWindows)
    }

    @Test func sixteenAndDuplicateModelNamesAllMap() throws {
        let many = (0..<16).map { Self.model("M\($0)", Double($0) / 20) }
        let row = try #require(Self.rows(usage: ["default": Self.modelUsage(many)]).first)
        #expect(row.modelWeekly.map(\.title) == many.map(\.name))
        let dup = try #require(Self.rows(usage: ["default": Self.modelUsage([Self.model("Sonnet", 0.1), Self.model("Sonnet", 0.2)])]).first)
        #expect(dup.modelWeekly.map(\.fraction) == [0.1, 0.2])
    }

    @Test func aPeerListPastTheCapIsCutToTheCap() throws {
        let many = (0..<(AccountUsage.maxModelWindows + 40)).map { Self.model("M\($0)", 0.1) }
        let row = try #require(Self.rows(usage: ["default": Self.modelUsage(many)]).first)
        #expect(row.modelWeekly.count == AccountUsage.maxModelWindows)
    }

    @Test func systemOnlyProviderHasOneRowWithoutLabel() throws {
        let rows = Self.rows()
        try #require(rows.count == 1)
        #expect(rows[0].id == "default")
        #expect(rows[0].accountLabel == nil)
        #expect(rows[0].providerName == "Claude")
        #expect(rows[0].icon == ProviderIcon.icon(for: Self.claude))
        #expect(rows[0].fiveHour == nil && rows[0].sevenDay == nil)
    }

    @Test func severalAccountsOfOneProviderAreLabelledAndOrdered() {
        let accounts = [
            Self.account("b", provider: "claude", label: "Work", created: 20),
            Self.account("a", provider: "claude", label: "Home", created: 10),
            Self.account("x", provider: "codex", label: "Codex Pro", created: 5)
        ]
        let rows = Self.rows(accounts, providers: [Self.claude, Self.codex])
        // Codex has a system row + one user account, so it is labelled too; order: provider, system, then createdAt.
        #expect(rows.map(\.id) == ["default", "a", "b", "default:codex", "x"])
        #expect(rows[0].accountLabel == AccountDisplay.systemLabel)
        #expect(rows[1].accountLabel == "Home" && rows[2].accountLabel == "Work")
        #expect(rows[4].accountLabel == "Codex Pro")
    }

    @Test func accountsFollowSettingsOrderLabelIgnoringCaseAndClaudeFirst() {
        // Created order is plex, Personal, alpha; Settings (the daemon's listing) sorts by label ignoring case.
        let accounts = [
            Self.account("p", label: "plex", created: 1),
            Self.account("q", label: "Personal", created: 2),
            Self.account("r", label: "alpha", created: 3)
        ]
        let rows = Self.rows(accounts, providers: [Self.codex, Self.claude])
        #expect(rows.map(\.id) == ["default", "r", "q", "p", "default:codex"])
    }

    @Test func providerWithOnlySystemAccountStaysUnlabelledNextToLabelledOne() throws {
        let accounts = [Self.account("a", label: "Home"), Self.account("b", label: "Work")]
        let rows = Self.rows(accounts, providers: [Self.claude, Self.codex])
        try #require(rows.count == 4)
        #expect(rows.prefix(3).allSatisfy { $0.accountLabel != nil })
        #expect(rows[3].id == "default:codex" && rows[3].accountLabel == nil)
    }

    @Test func daemonSystemAccountsInTheListAreNotDuplicated() {
        let accounts = [
            Self.account("default", label: "System"),
            Self.account("default:codex", provider: "codex", label: "System"),
            Self.account("plex", label: "Plex", created: 10),
            Self.account("personal", label: "Personal", created: 20)
        ]
        let rows = Self.rows(accounts, providers: [Self.claude, Self.codex])
        #expect(rows.map(\.id) == ["default", "personal", "plex", "default:codex"])
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows.prefix(3).allSatisfy { $0.accountLabel != nil })
        #expect(rows[3].accountLabel == nil)
    }

    @Test func providerWithOnlyDaemonSystemAccountStaysUnlabelledNextToLabelledOne() {
        let accounts = [
            Self.account("default", label: "System"),
            Self.account("default:codex", provider: "codex", label: "System"),
            Self.account("a", label: "Home")
        ]
        let rows = Self.rows(accounts, providers: [Self.claude, Self.codex])
        #expect(rows.map(\.id) == ["default", "a", "default:codex"])
        #expect(rows[0].accountLabel == AccountDisplay.systemLabel && rows[1].accountLabel == "Home")
        #expect(rows[2].accountLabel == nil)
    }

    @Test func missingUsageEntryGivesNoWindows() {
        let rows = Self.rows([Self.account("a", label: "Home")], usage: ["default": Self.usage(five: 0.4)])
        #expect(rows[0].fiveHour != nil)
        #expect(rows[1].fiveHour == nil && rows[1].sevenDay == nil && rows[1].plan == nil)
    }

    @Test func pastResetWindowIsKept() {
        let rows = Self.rows(usage: ["default": Self.usage(five: 0.9, resetsIn: -60, plan: "Claude Pro")])
        #expect(rows[0].fiveHour?.isPastReset == true)
        #expect(rows[0].fiveHour?.percentText == StatusBarModel.dash)
        #expect(rows[0].plan == "Claude Pro")
        #expect(rows[0].updatedText == "Updated 2 min ago")
    }

    @Test func staleUsageKeyIsIgnored() throws {
        let rows = Self.rows(usage: ["gone": Self.usage(five: 0.5), "default:codex": Self.usage(five: 0.5)])
        try #require(rows.count == 1)
        #expect(rows[0].fiveHour == nil)
    }

    @Test func providersHeightCap() {
        func height(_ content: CGFloat, queue: CGFloat = 0, sidebar: CGFloat) -> CGFloat {
            SidebarFooterMetrics.providersHeight(content: content, queue: queue, sidebar: sidebar)
        }
        #expect(height(100, sidebar: 800) == 100)
        #expect(height(900, sidebar: 800) == 360)
        #expect(height(900, sidebar: 200) == 68)
        #expect(height(900, sidebar: 100) == 0)
        // The queue card takes its height first (#1378): only the providers give way.
        #expect(height(100, queue: 80, sidebar: 800) == 100)
        #expect(height(900, queue: 80, sidebar: 800) == 280)
        #expect(height(900, queue: 80, sidebar: 200) == 0)
    }
}
