import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct LimitBannerModelTests {
    /// Sunday 2026-10-25 12:50 UTC.
    static let now = Date(timeIntervalSince1970: 1_792_932_600)
    static let locale = Locale(identifier: "en_US")
    static let utc = TimeZone(identifier: "UTC")!

    static func model(_ limit: AgentLimit, accountName: String? = nil, canSwitch: Bool = false, now: Date = now) -> LimitBannerModel {
        LimitBannerModel(limit: limit, accountName: accountName, canSwitchAccount: canSwitch, now: now, locale: locale, timeZone: utc)
    }

    /// ICU puts a narrow no-break space before AM/PM; compare as plain spaces.
    static func plain(_ text: String?) -> String? { text?.replacing("\u{202F}", with: " ") }

    @Test func theTitleNamesTheKind() {
        #expect(Self.model(AgentLimit(kind: .session)).title == "Session limit reached")
        #expect(Self.model(AgentLimit(kind: .weekly)).title == "Weekly limit reached")
        #expect(Self.model(AgentLimit(kind: .other)).title == "Usage limit reached")
    }

    @Test func aFutureResetSaysWhenRelativelyAndAbsolutely() {
        let sameDay = Self.model(AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(2 * 3600 + 10 * 60)))
        #expect(Self.plain(sameDay.resetText) == "Resets in 2 h 10 min (3:00 PM)")
        let soon = Self.model(AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(20)))
        #expect(Self.plain(soon.resetText) == "Resets in 1 min (12:50 PM)")
        let hour = Self.model(AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(3600)))
        #expect(Self.plain(hour.resetText) == "Resets in 1 h (1:50 PM)")
        // Another day names the weekday.
        let weekly = Self.model(AgentLimit(kind: .weekly, resetsAt: Self.now.addingTimeInterval(3 * 86400 + 2 * 3600 + 10 * 60)))
        #expect(Self.plain(weekly.resetText) == "Resets in 3 d 2 h (Wed 3:00 PM)")
    }

    /// #1399: with auto-resume on, the reset line says the agent carries on by itself.
    @Test func anAutoResumingLimitSaysItContinues() {
        let limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(3600))
        let model = LimitBannerModel(
            limit: limit, accountName: nil, canSwitchAccount: false, now: Self.now, autoResumes: true,
            locale: Self.locale, timeZone: Self.utc)
        #expect(Self.plain(model.resetText) == "Resets in 1 h (1:50 PM), then continues")
    }

    @Test func aPastOrUnknownResetHasNoResetText() {
        #expect(Self.model(AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-60))).resetText == nil)
        #expect(Self.model(AgentLimit(kind: .session, resetsAt: Self.now)).resetText == nil)
        #expect(Self.model(AgentLimit(kind: .session)).resetText == nil)
    }

    @Test func itIsShownOnlyWhileTheLimitIsInForce() {
        #expect(Self.model(AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(60))).isActive)
        #expect(Self.model(AgentLimit(kind: .session)).isActive)
        #expect(!Self.model(AgentLimit(kind: .session, resetsAt: Self.now)).isActive)
    }

    @Test func overageDoesNotChangeTheWording() {
        let reset = Self.now.addingTimeInterval(600)
        let plain = Self.model(AgentLimit(kind: .session, resetsAt: reset))
        #expect(Self.model(AgentLimit(kind: .session, resetsAt: reset, overageAvailable: true)) == plain)
        #expect(Self.model(AgentLimit(kind: .session, resetsAt: reset, overageAvailable: false)) == plain)
    }

    @Test func switchAccountShowsOnlyWhenItCan() {
        #expect(Self.model(AgentLimit(kind: .session), canSwitch: true).showsSwitchAccount)
        #expect(!Self.model(AgentLimit(kind: .session), canSwitch: false).showsSwitchAccount)
    }

    @Test func theAccountIsNamedOnlyWhenNotDefault() {
        let accounts = [AccountComponentsTests.account("work", label: "Work")]
        #expect(LimitBannerModel.accountName(for: AgentLimit(kind: .session, accountID: "work"), in: accounts) == "Work")
        // A limit the Default account hit names no account (nil), whatever the session is pinned to now.
        #expect(LimitBannerModel.accountName(for: AgentLimit(kind: .session), in: accounts) == nil)
        #expect(LimitBannerModel.accountName(for: AgentLimit(kind: .session, accountID: Account.defaultID), in: accounts) == nil)
        #expect(LimitBannerModel.accountName(for: nil, in: accounts) == nil)
        #expect(Self.model(AgentLimit(kind: .session), accountName: "Work").accountName == "Work")
    }

    @Test func switchChoicesAreTheOtherAccounts() {
        let accounts = [
            AccountComponentsTests.account("work", label: "Work"), AccountComponentsTests.account("home", label: "Home"),
        ]
        #expect(LimitBannerModel.switchChoices(accounts: accounts, current: "work").map(\.accountID) == [nil, "home"])
        #expect(LimitBannerModel.switchChoices(accounts: accounts, current: nil).map(\.accountID) == ["work", "home"])
        #expect(LimitBannerModel.switchChoices(accounts: accounts, current: Account.defaultID).map(\.accountID) == ["work", "home"])
        // Nothing else to switch to.
        #expect(LimitBannerModel.switchChoices(accounts: [], current: nil).isEmpty)
        // A removed pin (unavailable) isn't a choice either; every available account is (started or not: the host
        // confirms a started session's switch).
        #expect(LimitBannerModel.switchChoices(accounts: [], current: "gone").map(\.accountID) == [nil])
        #expect(LimitBannerModel.switchChoices(accounts: accounts, current: "gone").map(\.accountID) == [nil, "work", "home"])
    }

    @Test func theBannerHidesWhileATurnRuns() {
        let limit = AgentLimit(kind: .session)
        #expect(LimitBannerModel.bannerLimit(for: AgentActivity(limit: limit)) == limit)
        #expect(LimitBannerModel.bannerLimit(for: AgentActivity(isTurnActive: true, limit: limit)) == nil)
        #expect(LimitBannerModel.bannerLimit(for: AgentActivity()) == nil)
    }

    @Test func switchAccountNeedsAHandlerAndAChoice() {
        let choices = LimitBannerModel.switchChoices(accounts: [AccountComponentsTests.account("work", label: "Work")], current: nil)
        #expect(LimitBannerModel.canSwitchAccount(hasHandler: true, choices: choices))
        #expect(!LimitBannerModel.canSwitchAccount(hasHandler: false, choices: choices))
        #expect(!LimitBannerModel.canSwitchAccount(hasHandler: true, choices: []))
    }

    @Test func theUsageLinkFollowsTheProvider() {
        let claude = LimitBannerModel.claudeUsageURL
        #expect(LimitBannerModel.usageURL(for: nil) == claude)
        // An unreported or unavailable Claude keeps its link.
        #expect(LimitBannerModel.usageURL(for: .unknown(.claude)) == claude)
        let codex = ProviderInfo(id: "codex", displayName: "Codex", available: true)
        #expect(LimitBannerModel.usageURL(for: codex) == nil)
        let withPage = ProviderInfo(id: "codex", displayName: "Codex", available: true, usageURL: URL(string: "https://example.com/usage"))
        #expect(LimitBannerModel.usageURL(for: withPage)?.absoluteString == "https://example.com/usage")
    }

    @Test func theUsageURLIsThePlanUsagePage() {
        #expect(LimitBannerModel.claudeUsageURL.absoluteString == "https://claude.ai/settings/usage")
    }
}
