import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One choice in the account picker.
public struct AccountPickerEntry: Hashable, Sendable, Identifiable {
    /// nil is the System account.
    public var accountID: AccountID?
    public var title: String
    public var subtitle: String?
    public var needsReauth: Bool
    /// The selection names an account that is gone (removed, or not listed yet): offered so the picker still has a tag
    /// for it, with a warning.
    public var isUnavailable = false
    /// The project picker's "Use global default" choice (`accountID` nil); the session picker never has one.
    public var isInherit = false
    public var id: String { isInherit ? "inherit" : (accountID ?? Account.defaultID) }
}

public enum AccountPickerModel {
    /// Default first (nil id), then each account in the given order. A `selection` naming no listed account (a pin or
    /// project default whose account was removed) gets an extra "Unavailable account" entry last, so the picker always
    /// has a tag matching its selection.
    public static func entries(accounts: [Account], selection: AccountID? = nil) -> [AccountPickerEntry] {
        let defaultEntry = AccountPickerEntry(
            accountID: nil, title: AccountDisplay.systemLabel, subtitle: nil, needsReauth: false)
        var entries = [defaultEntry]
            + accounts.filter { !Account.isSystem($0.id) }.map {
                AccountPickerEntry(
                    accountID: $0.id, title: $0.label, subtitle: $0.email, needsReauth: $0.needsReauth)
            }
        if let id = tag(for: selection), !accounts.contains(where: { $0.id == id }) {
            entries.append(
                AccountPickerEntry(
                    accountID: id, title: AccountDisplay.unavailableLabel, subtitle: nil, needsReauth: false,
                    isUnavailable: true))
        }
        return entries
    }

    /// The project default picker: "Use global default (<name>)" first (nil = inherit), then Default (`default`, an explicit
    /// choice), then each account. A selection naming no account (neither nil, `default` nor listed) gets an extra
    /// "Unavailable account" entry last.
    public static func projectEntries(accounts: [Account], selection: AccountID?, global: AccountID?) -> [AccountPickerEntry] {
        let label = AccountDisplay.label(for: global, in: accounts)
        var entries = [
            AccountPickerEntry(
                accountID: nil, title: String(localized: "Use global default (\(label))", bundle: #bundle),
                subtitle: nil, needsReauth: false, isInherit: true),
            AccountPickerEntry(
                accountID: Account.defaultID, title: AccountDisplay.systemLabel, subtitle: nil,
                needsReauth: false),
        ]
        entries += accounts.filter { !Account.isSystem($0.id) }.map {
            AccountPickerEntry(accountID: $0.id, title: $0.label, subtitle: $0.email, needsReauth: $0.needsReauth)
        }
        if let selection, !Account.isSystem(selection), !accounts.contains(where: { $0.id == selection }) {
            entries.append(
                AccountPickerEntry(
                    accountID: selection, title: AccountDisplay.unavailableLabel, subtitle: nil, needsReauth: false,
                    isUnavailable: true))
        }
        return entries
    }

    /// The New Session sheet's first pick: the project's default, else the global default (`AccountDisplay.effectiveDefault`),
    /// as an entry tag; an account that isn't listed (removed, or not known yet) starts on Default (nil) instead.
    public static func newSessionSelection(projectDefault: AccountID?, globalDefault: AccountID?, accounts: [Account]) -> AccountID? {
        let id = tag(for: AccountDisplay.effectiveDefault(project: projectDefault, global: globalDefault))
        return id.flatMap { id in accounts.contains { $0.id == id } ? id : nil }
    }

    /// Whether the New Session sheet and the project menu offer an account picker: there are accounts, or a default (the
    /// project's or the global one) is set.
    public static func offersChoice(accounts: [Account], projectDefault: AccountID?, globalDefault: AccountID?) -> Bool {
        accounts.contains { !Account.isSystem($0.id) } || projectDefault != nil || globalDefault != nil
    }

    /// The entry tag for an account reference: the Default account (nil or `default`) is nil.
    public static func tag(for id: AccountID?) -> AccountID? {
        id.flatMap { Account.isSystem($0) ? nil : $0 }
    }
}

/// Chooses the Claude account (nil = Default). Shows a lock glyph as a hint when `isLocked` (the session already
/// started; changing it asks first in the host and restarts the conversation). Never disabled. The caller sets the accessibility identifier.
public struct AccountPicker: View {
    private let accounts: [Account]
    @Binding private var selection: AccountID?
    private let isLocked: Bool

    public init(accounts: [Account], selection: Binding<AccountID?>, isLocked: Bool = false) {
        self.accounts = accounts
        self._selection = selection
        self.isLocked = isLocked
    }

    /// A locked picker stays enabled and shows the lock glyph.
    var showsLockGlyph: Bool { isLocked }

    public var body: some View {
        let entries = AccountPickerModel.entries(accounts: accounts, selection: selection)
        HStack(spacing: Spacing.s) {
            Picker(selection: normalizedSelection) {
                ForEach(entries) { entry in
                    AccountPickerEntryRow(entry: entry).tag(entry.accountID)
                }
            } label: {
                Text("Account", bundle: #bundle)
            }
            if showsLockGlyph {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                    .help(Text("Changing the account starts a new conversation", bundle: #bundle))
                    .accessibilityLabel(Text("Locked", bundle: #bundle))
            }
        }
    }

    /// `default` and nil are the same choice; the Default entry's tag is nil.
    private var normalizedSelection: Binding<AccountID?> {
        Binding(get: { AccountPickerModel.tag(for: selection) }, set: { selection = $0 })
    }
}

/// One account picker entry's label, for any picker over `AccountPickerEntry`s (the caller adds `.tag(entry.accountID)`):
/// an unavailable or signed-out account gets the warning glyph and a hint saying why. `showsSubtitle` adds the email.
public struct AccountPickerEntryRow: View {
    private let entry: AccountPickerEntry
    private let showsSubtitle: Bool

    public init(entry: AccountPickerEntry, showsSubtitle: Bool = true) {
        self.entry = entry
        self.showsSubtitle = showsSubtitle
    }

    var text: String {
        guard showsSubtitle, let subtitle = entry.subtitle else { return entry.title }
        return "\(entry.title) (\(subtitle))"
    }

    public var body: some View {
        if entry.isUnavailable {
            warning.accessibilityHint(Text("The account was removed", bundle: #bundle))
        } else if entry.needsReauth {
            warning.accessibilityHint(Text("Needs sign-in again", bundle: #bundle))
        } else {
            Text(verbatim: text)
        }
    }

    private var warning: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
    }
}
