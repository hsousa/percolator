import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The grouped provider/account picker (#231): a menu of accounts under their provider's heading, closed as
/// `[logo] Provider (Account)`. `id` is the menu's accessibility id; the caller builds `groups` (`ProviderAccountChoices.groups`).
/// An unavailable provider's group stays listed, its rows disabled (but for the current pick) with the reason as help;
/// `onSetUp` adds a "Set up <name>…" item per such provider (#457).
public struct ProviderAccountPicker: View {
    private let groups: [ProviderAccountGroup]
    @Binding private var selection: ProviderAccountChoice
    private let title: LocalizedStringKey
    private let identifier: String
    private let onSetUp: ((ProviderID) -> Void)?

    public init(
        title: LocalizedStringKey, id: String, groups: [ProviderAccountGroup], selection: Binding<ProviderAccountChoice>,
        onSetUp: ((ProviderID) -> Void)? = nil
    ) {
        self.title = title
        self.identifier = id
        self.groups = groups
        self._selection = selection
        self.onSetUp = onSetUp
    }

    private var inStatusBar = false

    /// What the menu shows (the toolbar's equality, #1071): its id, groups and current pick.
    struct Shown: Equatable {
        var id: String
        var groups: [ProviderAccountGroup]
        var selection: ProviderAccountChoice
    }

    var shown: Shown { Shown(id: identifier, groups: groups, selection: selection) }

    /// As a toolbar row item (#1071): no form label or system indicator, the row's font, primary text like its other menus.
    func statusBarStyle() -> Self {
        var copy = self
        copy.inStatusBar = true
        return copy
    }

    public var body: some View {
        if inStatusBar {
            menu.menuIndicator(.hidden).tint(.primary).foregroundStyle(.primary)
        } else {
            LabeledContent(title) { menu }
        }
    }

    /// One section per provider. Rows are checkmark toggles, not an inline `Picker`: a menu ignores `.disabled` on a
    /// picker's tagged rows, and an unavailable provider's rows (but the current pick) must not be pickable (#457).
    private var menuContent: some View {
        ForEach(groups) { group in
            Section {
                ForEach(group.rows) { row in
                    Toggle(isOn: Binding(get: { selection == row.choice }, set: { if $0 { selection = row.choice } })) {
                        ProviderAccountRowLabel(row: row)
                    }
                    .disabled(!group.isSelectable(row, selection: selection))
                    .help(group.unavailableReason ?? "")
                }
            } header: {
                Text(verbatim: group.provider.available
                    ? ProviderDisplay.name(for: group.provider)
                    : "\(ProviderDisplay.name(for: group.provider)) (\(String(localized: "unavailable", bundle: #bundle)))")
                    .help(group.unavailableReason ?? "")
            }
        }
    }

    private var menu: some View {
        Menu {
            menuContent
            if let onSetUp {
                let unavailable = groups.filter { !$0.provider.available && $0.isListed }
                if !unavailable.isEmpty { Divider() }
                ForEach(unavailable) { group in
                    Button(String(localized: "Set up \(ProviderDisplay.name(for: group.provider))…", bundle: #bundle)) { onSetUp(group.id) }
                        .help(group.unavailableReason ?? "")
                        .accessibilityIdentifier("\(identifier)-setup-\(group.id.rawValue)")
                }
            }
        } label: {
            closedLabel
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityValue(Text(verbatim: closedText))
        .accessibilityIdentifier(identifier)
    }

    /// A menu label draws an image at its own size, so the mark is a pre-sized `NSImage` (`ProviderMark.menuImage`).
    @ViewBuilder private var closedLabel: some View {
        if let provider = groups.first(where: { $0.id == selection.provider })?.provider, !provider.available {
            // A provider that can't run here: warn on the picker itself, with the reason.
            Label { Text(verbatim: closedText) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .help(provider.unavailableReason ?? String(localized: "Not available on this Mac", bundle: #bundle))
        } else if let provider = groups.first(where: { $0.id == selection.provider })?.provider,
           let mark = ProviderMark.menuImage(for: ProviderIcon.icon(for: provider)) {
            Label { Text(verbatim: closedText) } icon: { mark }
        } else {
            Text(verbatim: closedText)
        }
    }

    private var closed: (provider: ProviderInfo?, account: String?) {
        ProviderAccountChoices.closedLabel(groups: groups, selection: selection)
    }

    /// `Provider (Account)`; just the account (or the selected row's title) on a host with one provider.
    private var closedText: String {
        let parts = closed
        let row = groups.flatMap(\.rows).first { $0.choice == selection }
        let account = parts.account ?? (parts.provider == nil ? row?.title : nil)
        switch (parts.provider, account) {
        case let (provider?, account?): return "\(ProviderDisplay.name(for: provider)) (\(account))"
        case let (provider?, nil): return ProviderDisplay.name(for: provider)
        case let (nil, account?): return account
        case (nil, nil): return row?.title ?? ""
        }
    }
}

/// One row of the picker's menu: `Title (caption)`, with a warning glyph for a signed-out or removed account.
struct ProviderAccountRowLabel: View {
    let row: ProviderAccountGroup.Row

    private var text: String { row.caption.map { "\(row.title) (\($0))" } ?? row.title }

    var body: some View {
        if row.isUnavailable {
            warning.accessibilityHint(Text("The account was removed", bundle: #bundle))
        } else if row.needsReauth {
            warning.accessibilityHint(Text("Needs sign-in again", bundle: #bundle))
        } else {
            Text(verbatim: text)
        }
    }

    private var warning: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
    }
}
