import Foundation
import PercolatorProtocol

/// One pick of the grouped provider/account picker (#231).
public struct ProviderAccountChoice: Hashable, Sendable {
    public var provider: ProviderID
    /// nil: inherit the provider's global default account (the project picker's "Use global default" row).
    public var accountID: AccountID?

    public init(provider: ProviderID, accountID: AccountID?) {
        self.provider = provider
        self.accountID = accountID
    }
}

/// One provider's rows in the picker.
public struct ProviderAccountGroup: Equatable, Sendable, Identifiable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var choice: ProviderAccountChoice
        /// "System", the account's label, or "Use global default (<name>)".
        public var title: String
        /// A System account's email or "Signed out"; a named account's email.
        public var caption: String?
        public var needsReauth: Bool
        /// The selection names an account that is gone (removed, or not listed yet).
        public var isUnavailable: Bool
        public var id: String { "\(choice.provider.rawValue)|\(choice.accountID ?? "inherit")" }
    }

    public var provider: ProviderInfo
    public var rows: [Row]
    public var id: ProviderID { provider.id }
    /// Why the provider can't run here (`ProviderAvailability.explanation`, else a generic sentence); nil while it can.
    /// The picker shows such a group disabled (all but the current selection) with a "Set up…" action (#457).
    public var unavailableReason: String? {
        provider.available ? nil : ProviderAvailability.reasonText(provider)
    }
    /// The host lists the provider (false: the selection's provider the host doesn't offer, `ProviderInfo.unknown`):
    /// only a listed one can be set up in Settings > Agents.
    public var isListed = true

    /// Whether `row` can be picked: every row of an available provider; of an unavailable one only the current
    /// selection (so the picker can still show it).
    public func isSelectable(_ row: Row, selection: ProviderAccountChoice) -> Bool {
        provider.available || row.choice == selection
    }
}

/// The grouped provider/account picker's rows, labels and selections for the project default and New Session. Pure.
public enum ProviderAccountChoices {
    public static var systemLabel: String { AccountDisplay.systemLabel }

    /// The groups: every provider the host lists, in its order (an unavailable one stays, shown disabled with its reason
    /// and a way to set it up, #457), plus the selection's provider when the host doesn't list it, each with its rows: the inherit row (`offersInherit`), System, then the provider's
    /// accounts in list order, then "Unavailable account" when the selection names an account that isn't listed.
    public static func groups(
        providers: [ProviderInfo], accounts: [Account], globalDefaults: [ProviderID: AccountID],
        offersInherit: Bool, selection: ProviderAccountChoice
    ) -> [ProviderAccountGroup] {
        var shown = providers
        if !shown.contains(where: { $0.id == selection.provider }) {
            shown.append(providers.first { $0.id == selection.provider } ?? .unknown(selection.provider))
        }
        return shown.map { info in
            let own = ProviderAccounts.accounts(for: info.id, in: accounts)
            let systemID = Account.systemID(for: info.id)
            let system = own.first { $0.id == systemID }
            var rows: [ProviderAccountGroup.Row] = []
            if offersInherit {
                let global = globalDefaults[info.id].flatMap { id in own.first { $0.id == id } }
                rows.append(.init(
                    choice: .init(provider: info.id, accountID: nil),
                    title: String(localized: "Use global default (\(global?.label ?? systemLabel))"),
                    caption: nil, needsReauth: false, isUnavailable: false))
            }
            rows.append(.init(
                choice: .init(provider: info.id, accountID: systemID), title: systemLabel, caption: caption(of: system),
                needsReauth: system?.needsReauth ?? false, isUnavailable: false))
            for account in own where !Account.isSystem(account.id) {
                rows.append(.init(
                    choice: .init(provider: info.id, accountID: account.id), title: account.label, caption: caption(of: account),
                    needsReauth: account.needsReauth, isUnavailable: false))
            }
            if selection.provider == info.id, let id = selection.accountID,
               !rows.contains(where: { $0.choice.accountID == id }) {
                rows.append(.init(
                    choice: selection, title: AccountDisplay.unavailableLabel, caption: nil, needsReauth: false, isUnavailable: true))
            }
            var group = ProviderAccountGroup(provider: info, rows: rows)
            group.isListed = providers.contains { $0.id == info.id }
            return group
        }
    }

    private static func caption(of account: Account?) -> String? {
        guard let account else { return nil }
        if Account.isSystem(account.id) {
            return account.needsReauth ? String(localized: "Signed out") : account.email
        }
        return account.email
    }

    /// The closed picker's label as `[logo] Provider (Account)`: the provider part is nil on a host with one provider,
    /// the account part when the provider offers nothing beyond System (and the inherit row).
    public static func closedLabel(
        groups: [ProviderAccountGroup], selection: ProviderAccountChoice
    ) -> (provider: ProviderInfo?, account: String?) {
        guard let group = groups.first(where: { $0.id == selection.provider }) else { return (nil, nil) }
        let row = group.rows.first { $0.choice == selection }
        let plain = group.rows.filter { !$0.choice.isInheritRow }.count <= 1
        let account = plain || row == nil ? nil : row?.title
        return (groups.count > 1 ? group.provider : nil, account)
    }

    /// A project's current selection: its default provider (else Claude) and account. A System id of the project's
    /// provider (or plain `default`) reads as that provider's System row; one of another provider is skipped by the
    /// daemon, so it reads as inherit.
    public static func selection(of project: Project) -> ProviderAccountChoice {
        let provider = project.defaultProvider ?? .claude
        return ProviderAccountChoice(provider: provider, accountID: normalized(project.defaultAccountID, for: provider))
    }

    /// `id` as a selection for `provider`: System ids become the provider's own System id, another provider's System id
    /// is nil (inherit), anything else is kept.
    public static func normalized(_ id: AccountID?, for provider: ProviderID) -> AccountID? {
        guard let id else { return nil }
        guard Account.isSystem(id) else { return id }
        if let owner = Account.systemProvider(of: id), owner != provider { return nil }
        return Account.systemID(for: provider)
    }

    /// What `project.setDefault` carries for a pick.
    public static func projectDefaultParams(_ choice: ProviderAccountChoice, projectID: ProjectID) -> SetProjectDefaultParams {
        SetProjectDefaultParams(
            projectID: projectID, provider: choice.provider == .claude ? nil : choice.provider, accountID: choice.accountID)
    }

    /// New Session's first pick: the project's default provider while it is available (else Claude while it is, else the
    /// first available one; Claude when none is listed), and that provider's account: the project's default if it applies,
    /// else the provider's global default if it is listed, else its System account.
    public static func newSessionSelection(
        project: Project, providers: [ProviderInfo], accounts: [Account], globalDefaults: [ProviderID: AccountID]
    ) -> ProviderAccountChoice {
        let available = providers.filter(\.available)
        let effective = ProviderAvailability.effectiveProvider(of: project, in: providers)
        let provider: ProviderID
        if effective != .claude || available.isEmpty || available.contains(where: { $0.id == .claude }) {
            provider = effective
        } else {
            provider = available[0].id
        }
        // The project's default applies only while its provider is the one chosen.
        let projectDefault = (project.defaultProvider ?? .claude) == provider ? normalized(project.defaultAccountID, for: provider) : nil
        let own = ProviderAccounts.accounts(for: provider, in: accounts)
        let listed: (AccountID?) -> AccountID? = { id in id.flatMap { id in own.contains { $0.id == id } ? id : nil } }
        let account = listed(projectDefault) ?? listed(normalized(globalDefaults[provider], for: provider))
        return ProviderAccountChoice(provider: provider, accountID: account ?? Account.systemID(for: provider))
    }
}

extension ProviderAccountChoice {
    /// The "Use global default" row.
    fileprivate var isInheritRow: Bool { accountID == nil }
}
