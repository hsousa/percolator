import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct FooterModelTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true, usageWindows: true, icon: "claude")
    static let codex = ProviderInfo(id: .codex, displayName: "Codex", available: true, usageWindows: true, icon: "codex")

    static func account(_ id: String, provider: String = "claude", label: String, created: TimeInterval = 0, reauth: Bool = false) -> Account {
        Account(id: id, provider: provider, label: label, needsReauth: reauth, createdAt: Date(timeIntervalSince1970: created))
    }

    static func usage(five: Double? = nil, resetsIn: TimeInterval = 3600, plan: String? = nil) -> AccountUsage {
        AccountUsage(
            fiveHour: five.map { UsageWindow(utilization: $0, resetsAt: now.addingTimeInterval(resetsIn)) },
            updatedAt: now.addingTimeInterval(-120), plan: plan)
    }

    static func rows(
        _ accounts: [Account] = [], usage: [AccountID: AccountUsage] = [:], providers: [ProviderInfo] = [claude]
    ) -> [FooterAccountRow] {
        FooterAccounts.rows(
            accounts: accounts, usage: usage, providers: providers, now: now, locale: Locale(identifier: "en_US"),
            timeZone: TimeZone(identifier: "UTC")!)
    }

    @Test func systemOnlyProviderHasOneRowWithoutLabel() {
        let rows = Self.rows()
        #expect(rows.count == 1)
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

    @Test func providerWithOnlySystemAccountStaysUnlabelledNextToLabelledOne() {
        let accounts = [Self.account("a", label: "Home"), Self.account("b", label: "Work")]
        let rows = Self.rows(accounts, providers: [Self.claude, Self.codex])
        #expect(rows.count == 4)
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

    @Test func staleUsageKeyIsIgnored() {
        let rows = Self.rows(usage: ["gone": Self.usage(five: 0.5), "default:codex": Self.usage(five: 0.5)])
        #expect(rows.count == 1)
        #expect(rows[0].fiveHour == nil)
    }

    @Test func footerHeightCap() {
        #expect(SidebarFooterMetrics.height(content: 100, sidebar: 800) == 100)
        #expect(SidebarFooterMetrics.height(content: 900, sidebar: 800) == 360)
        #expect(SidebarFooterMetrics.height(content: 900, sidebar: 200) == 68)
        #expect(SidebarFooterMetrics.height(content: 900, sidebar: 100) == 0)
    }
}
