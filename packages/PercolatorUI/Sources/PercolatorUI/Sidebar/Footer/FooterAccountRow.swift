import Foundation
import PercolatorClient
import PercolatorProtocol

/// One account line of the sidebar footer: a provider's System account or one of its accounts, with the usage windows
/// its popover shows. Pure.
public struct FooterAccountRow: Equatable, Identifiable, Sendable {
    /// The usage key: the account's id, or the provider's System id.
    public var id: String
    public var provider: ProviderID
    public var icon: ProviderIcon
    /// "Claude".
    public var providerName: String
    /// Only when the provider has more than one row.
    public var accountLabel: String?
    /// The account's name for the popover header, always set (the System account reads "System").
    public var accountName: String
    /// Raw plan as the provider reports it ("Claude Pro"); nil when unknown.
    public var plan: String?
    public var fiveHour: StatusBarModel.WindowRow?
    public var sevenDay: StatusBarModel.WindowRow?
    /// Per-model weekly windows in the daemon's order, each titled with the model's name; empty without any.
    public var modelWeekly: [StatusBarModel.WindowRow]
    /// "Updated 2 min ago"; nil without a usage entry.
    public var updatedText: String?
    /// The popover's pace headline (#826); the rows carry their hints (`WindowRow.atRisk`).
    public var pace: UsagePace

    public init(
        id: String, provider: ProviderID, icon: ProviderIcon, providerName: String, accountLabel: String?, accountName: String,
        plan: String?, fiveHour: StatusBarModel.WindowRow?, sevenDay: StatusBarModel.WindowRow?,
        modelWeekly: [StatusBarModel.WindowRow] = [], updatedText: String?, pace: UsagePace = .none
    ) {
        self.pace = pace
        self.id = id
        self.provider = provider
        self.icon = icon
        self.providerName = providerName
        self.accountLabel = accountLabel
        self.accountName = accountName
        self.plan = plan
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.modelWeekly = modelWeekly
        self.updatedText = updatedText
    }

    /// What the footer row reads beside its mark (#364): the account's name, or the provider's name when the provider
    /// has nothing but its System row ("System" alone would say nothing; the mark names the provider otherwise).
    public var displayLabel: String { accountLabel ?? providerName }

    public var hasWindows: Bool { fiveHour != nil || sevenDay != nil || !modelWeekly.isEmpty }
}

public enum FooterAccounts {
    /// One row per provider System account + one per user account, providers as Settings > Accounts orders them (Claude first, then the host's order),
    /// System first, then accounts by label ignoring case, ties by id (the daemon's `AccountStore.listed` order). System entries in `accounts` (the daemon lists them) are ignored and
    /// re-synthesized, as in `ProviderAccountChoices`. A usage entry whose key matches no row is ignored; a row without an entry has no windows.
    public static func rows(
        accounts: [Account], usage: [AccountID: AccountUsage], providers: [ProviderInfo],
        now: Date, locale: Locale, timeZone: TimeZone
    ) -> [FooterAccountRow] {
        (providers.filter { $0.id == .claude } + providers.filter { $0.id != .claude }).flatMap { info -> [FooterAccountRow] in
            let provider = info.id
            let own = accounts.filter { ProviderID($0.provider) == provider }
            let mine = own.filter { !Account.isSystem($0.id) }.sorted {
                let order = $0.label.localizedCaseInsensitiveCompare($1.label)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            let labelled = !mine.isEmpty
            let effective = ProviderInfo.effective(info)
            func make(id: AccountID, name: String) -> FooterAccountRow {
                let entry = usage[id]
                let pace = UsagePace(entry, now: now, locale: locale, timeZone: timeZone)
                return FooterAccountRow(
                    id: id, provider: provider, icon: ProviderIcon.icon(for: effective),
                    providerName: ProviderDisplay.name(for: effective), accountLabel: labelled ? name : nil, accountName: name,
                    plan: entry?.plan,
                    fiveHour: entry?.fiveHour.map {
                        StatusBarModel.windowRow(
                            $0, fallbackTitle: StatusBarModel.fiveHourTitle, fallbackLength: StatusBarModel.fiveHourWindow,
                            now: now, locale: locale, timeZone: timeZone, atRisk: pace.fiveHourAtRisk)
                    },
                    sevenDay: entry?.sevenDay.map {
                        StatusBarModel.windowRow(
                            $0, fallbackTitle: StatusBarModel.sevenDayTitle, fallbackLength: StatusBarModel.sevenDayWindow,
                            now: now, locale: locale, timeZone: timeZone, atRisk: pace.sevenDayAtRisk)
                    },
                    modelWeekly: StatusBarModel.modelRows(entry, pace: pace, now: now, locale: locale, timeZone: timeZone),
                    updatedText: entry.map { StatusBarModel.updatedText($0.updatedAt, now: now, locale: locale) },
                    pace: pace)
            }
            let system = make(id: Account.systemID(for: provider), name: AccountDisplay.systemLabel)
            return [system] + mine.map { make(id: $0.id, name: $0.label) }
        }
    }
}
