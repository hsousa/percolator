import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One choice in the account picker.
public struct AccountPickerEntry: Hashable, Sendable, Identifiable {
    /// nil is the Default account.
    public var accountID: AccountID?
    public var title: String
    public var subtitle: String?
    public var needsReauth: Bool
    /// The selection names an account that is gone (removed, or not listed yet): offered so the picker still has a tag
    /// for it, with a warning.
    public var isUnavailable = false
    public var id: String { accountID ?? Account.defaultID }
}

public enum AccountPickerModel {
    /// Default first (nil id), then each account in the given order. A `selection` naming no listed account (a pin or
    /// project default whose account was removed) gets an extra "Unavailable account" entry last, so the picker always
    /// has a tag matching its selection.
    public static func entries(accounts: [Account], selection: AccountID? = nil) -> [AccountPickerEntry] {
        let defaultEntry = AccountPickerEntry(
            accountID: nil, title: String(localized: "Default", bundle: #bundle), subtitle: nil, needsReauth: false)
        var entries = [defaultEntry]
            + accounts.map {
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

    /// The entry tag for an account reference: the Default account (nil or `default`) is nil.
    public static func tag(for id: AccountID?) -> AccountID? {
        id == Account.defaultID ? nil : id
    }
}

/// Chooses the Claude account (nil = Default). Disabled with a lock glyph when `isLocked` (the session already
/// started). The caller sets the accessibility identifier.
public struct AccountPicker: View {
    private let accounts: [Account]
    @Binding private var selection: AccountID?
    private let isLocked: Bool

    public init(accounts: [Account], selection: Binding<AccountID?>, isLocked: Bool = false) {
        self.accounts = accounts
        self._selection = selection
        self.isLocked = isLocked
    }

    /// A locked picker can't be changed and shows the lock glyph.
    var isDisabled: Bool { isLocked }
    var showsLockGlyph: Bool { isLocked }

    public var body: some View {
        let entries = AccountPickerModel.entries(accounts: accounts, selection: selection)
        HStack(spacing: Spacing.s) {
            Picker(selection: normalizedSelection) {
                ForEach(entries) { entry in
                    label(for: entry).tag(entry.accountID)
                }
            } label: {
                Text("Account", bundle: #bundle)
            }
            .disabled(isDisabled)
            if showsLockGlyph {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                    .help(Text("The account is fixed once the session has started", bundle: #bundle))
                    .accessibilityLabel(Text("Locked", bundle: #bundle))
            }
        }
    }

    /// `default` and nil are the same choice; the Default entry's tag is nil.
    private var normalizedSelection: Binding<AccountID?> {
        Binding(get: { AccountPickerModel.tag(for: selection) }, set: { selection = $0 })
    }

    @ViewBuilder
    private func label(for entry: AccountPickerEntry) -> some View {
        let text = entry.subtitle.map { "\(entry.title) (\($0))" } ?? entry.title
        if entry.isUnavailable {
            Label {
                Text(verbatim: text)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .accessibilityHint(Text("The account was removed", bundle: #bundle))
        } else if entry.needsReauth {
            Label {
                Text(verbatim: text)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .accessibilityHint(Text("Needs sign-in again", bundle: #bundle))
        } else {
            Text(verbatim: text)
        }
    }
}
