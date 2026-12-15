import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the usage limit banner says: which limit, when it resets, whose account, and whether the person can switch
/// account. Pure, so the wording is tested; `now`, `locale` and `timeZone` are injected for that.
public struct LimitBannerModel: Equatable, Sendable {
    /// Claude's plan usage page ("Get more usage").
    public static let claudeUsageURL = URL(string: "https://claude.ai/settings/usage")!

    /// The page "Get more usage" opens for a provider (`ProviderInfo.effective`): nil hides the button.
    public static func usageURL(for provider: ProviderInfo?) -> URL? { ProviderInfo.effective(provider).usageURL }

    public let title: String
    /// "Resets in 2 h 10 min (3:00 PM)", "…, then continues" when the agents resume on their own; nil when the reset time is unknown or already past.
    public let resetText: String?
    /// The account that hit the limit, only when it isn't Default.
    public let accountName: String?
    public let showsSwitchAccount: Bool
    /// The limit is still in force at `now`: the banner shows only then.
    public let isActive: Bool

    /// `autoResumes`: the session's agents continue on their own after the reset (#1399, `agent.autoResumeOnLimit`), so the
    /// reset line says when it continues.
    public init(
        limit: AgentLimit, accountName: String?, canSwitchAccount: Bool, now: Date,
        autoResumes: Bool = false,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) {
        // `overageAvailable` deliberately doesn't change the wording: "Get more usage" covers both cases.
        title = switch limit.kind {
        case .session: String(localized: "Session limit reached", bundle: #bundle)
        case .weekly: String(localized: "Weekly limit reached", bundle: #bundle)
        case .other: String(localized: "Usage limit reached", bundle: #bundle)
        }
        isActive = limit.isActive(at: now)
        if let resetsAt = limit.resetsAt, resetsAt > now {
            let relative = Self.relative(resetsAt.timeIntervalSince(now))
            let absolute = Self.absolute(resetsAt, now: now, locale: locale, timeZone: timeZone)
            resetText = autoResumes
                ? String(localized: "Resets in \(relative) (\(absolute)), then continues", bundle: #bundle)
                : String(localized: "Resets in \(relative) (\(absolute))", bundle: #bundle)
        } else {
            resetText = nil
        }
        self.accountName = accountName
        showsSwitchAccount = canSwitchAccount
    }

    /// Whole minutes, rounded up so a reset under a minute away still reads "1 min"; days and hours for longer waits.
    static func relative(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded(.up)))
        let days = minutes / 1440, hours = minutes % 1440 / 60, mins = minutes % 60
        if days > 0 {
            return hours > 0
                ? String(localized: "\(days) d \(hours) h", bundle: #bundle) : String(localized: "\(days) d", bundle: #bundle)
        }
        if hours > 0 {
            return mins > 0
                ? String(localized: "\(hours) h \(mins) min", bundle: #bundle) : String(localized: "\(hours) h", bundle: #bundle)
        }
        return String(localized: "\(mins) min", bundle: #bundle)
    }

    /// The time alone for a reset later today, else with the weekday (a weekly reset is days away). The notification
    /// body uses it too, so both say a reset time the same way.
    public static func absolute(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        NotificationText.resetTime(date, now: now, locale: locale, timeZone: timeZone)
    }

    /// The limit the banner shows for `activity`: none while a turn runs (starting one clears the limit anyway).
    public static func bannerLimit(for activity: AgentActivity) -> AgentLimit? {
        activity.isTurnActive ? nil : activity.limit
    }

    /// Switch account shows only when the view can switch (`hasHandler`) and there is an account to switch to.
    static func canSwitchAccount(hasHandler: Bool, choices: [AccountPickerEntry]) -> Bool {
        hasHandler && !choices.isEmpty
    }

    /// The name to show for the account that hit `limit`: the one the limit names (nil or `default` is Default, shown as
    /// nil), never the session's current pin, which may have changed since.
    public static func accountName(for limit: AgentLimit?, in accounts: [Account]) -> String? {
        guard let id = AccountPickerModel.tag(for: limit?.accountID) else { return nil }
        return AccountDisplay.label(for: id, in: accounts)
    }

    /// The accounts the session could switch to: every listed one but its current one (Default included). A started
    /// session is included: switching it asks first (the host's confirmation) and restarts its conversation.
    public static func switchChoices(accounts: [Account], current: AccountID?) -> [AccountPickerEntry] {
        let currentTag = AccountPickerModel.tag(for: current)
        return AccountPickerModel.entries(accounts: accounts, selection: current)
            .filter { !$0.isUnavailable && $0.accountID != currentTag }
    }
}
