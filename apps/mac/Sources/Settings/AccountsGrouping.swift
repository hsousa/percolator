import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Settings > Accounts by provider: which providers get a section, who is in it and what its default picker shows.
/// Pure, so the unit tests pin it.
enum AccountsGrouping {
    struct Group: Equatable, Identifiable {
        var provider: ProviderInfo
        /// The registered accounts (never the System one).
        var accounts: [Account]
        /// The provider's System account (the person's own login), when the daemon lists it.
        var system: Account?
        var id: ProviderID { provider.id }
    }

    /// One group per provider, in the host's order with Claude first when listed: every available provider, and any
    /// provider that still has accounts (an unavailable one, or one the host doesn't list, which then reads as
    /// `ProviderInfo.unknown`). An unavailable provider without accounts has no group.
    static func groups(accounts: [Account], providers: [ProviderInfo]) -> [Group] {
        var ordered = providers.filter { $0.id == .claude } + providers.filter { $0.id != .claude }
        var seen = Set<ProviderID>()
        ordered = ordered.filter { seen.insert($0.id).inserted }
        for account in accounts where !Account.isSystem(account.id) {
            let id = ProviderID(account.provider)
            if seen.insert(id).inserted { ordered.append(.unknown(id)) }
        }
        return ordered.compactMap { info in
            let all = accounts.filter { ProviderID($0.provider) == info.id }
            let own = all.filter { !Account.isSystem($0.id) }
            return info.available || !own.isEmpty ? Group(provider: info, accounts: own, system: all.first { $0.id == Account.systemID(for: info.id) }) : nil
        }
    }

    /// Sections per provider only with two or more groups; one group keeps the single-list layout.
    static func showsGroups(providers: [ProviderInfo], accounts: [Account]) -> Bool {
        groups(accounts: accounts, providers: providers).count >= 2
    }

    /// The picker tag for a provider's default: its account when that account is listed under the provider, else nil
    /// (Default), for none or one that is gone or belongs to another provider.
    static func defaultSelection(provider: ProviderID, defaultAccountIDs: [ProviderID: AccountID], accounts: [Account]) -> AccountID? {
        guard let id = AccountPickerModel.tag(for: defaultAccountIDs[provider]),
              accounts.contains(where: { $0.id == id && ProviderID($0.provider) == provider })
        else { return nil }
        return id
    }

    /// Where a System row says its provider keeps its login.
    static func defaultHome(for provider: ProviderID) -> String { ProviderDisplay.home(for: provider) }

    /// The provider a single-list layout is about: its one group's, else Claude.
    static func soleProvider(groups: [Group]) -> ProviderID { groups.count == 1 ? groups[0].provider.id : .claude }

    /// The single list's default picker selection: its sole provider's global default (nil: Default; a gone account
    /// keeps its tag so the picker can warn).
    static func singleListDefault(provider: ProviderID, defaultAccountIDs: [ProviderID: AccountID]) -> AccountID? {
        AccountPickerModel.tag(for: defaultAccountIDs[provider])
    }

    /// The provider `account.setDefault` names: nil (Claude on the wire, as before providers) for Claude.
    static func defaultProviderToSend(_ provider: ProviderID) -> ProviderID? { provider == .claude ? nil : provider }

    // MARK: Add Account

    /// The providers a new account can be for: the available ones, Claude first, then the host's order.
    static func loginProviders(_ providers: [ProviderInfo]) -> [ProviderInfo] {
        let available = providers.filter(\.available)
        return available.filter { $0.id == .claude } + available.filter { $0.id != .claude }
    }

    /// The provider picker shows when adding with two or more available providers.
    static func showsProviderPicker(isAdd: Bool, available: [ProviderInfo]) -> Bool { isAdd && available.count >= 2 }

    /// The provider an account signs in to: an existing account's own, else the pick while it is available, else the
    /// first available one (the only one when the picker is hidden), else Claude (nothing reported).
    static func loginProvider(existing: Account?, chosen: ProviderID?, available: [ProviderInfo]) -> ProviderID {
        if let existing { return ProviderID(existing.provider) }
        if let chosen, available.contains(where: { $0.id == chosen }) { return chosen }
        return available.first?.id ?? .claude
    }

    /// The provider `account.create` names: explicit when the picker is shown or it isn't Claude, else nil (a
    /// Claude-only host's wire is unchanged).
    static func createProvider(_ provider: ProviderID, pickerShown: Bool) -> ProviderID? {
        pickerShown || provider != .claude ? provider : nil
    }
}
