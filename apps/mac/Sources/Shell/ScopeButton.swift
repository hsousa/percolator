import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Settings page's scope column (#249): every cell is this wide, so the column lines up across rows.
enum ScopeColumn {
    static let width: CGFloat = 30
}

extension SettingScope.Tint {
    /// The scope icon's colour: User secondary, Shared accent, an override orange, Default (and host rows) dimmed.
    var color: Color {
        switch self {
        case .secondary: .secondary
        case .accent: .accentColor
        case .orange: .statusWaiting
        case .dimmed: .secondary.opacity(0.45)
        }
    }
}

extension SettingScopeAction {
    /// The menu item's accessibility id: `settings-scope-<key>-<user|shared|share|revert|reset>`.
    func accessibilityID(in scope: SettingScope) -> String {
        let suffix = switch self {
        case .useUser: "user"
        case .useShared: "shared"
        case .shareThisValue: "share"
        case .revertToShared: "revert"
        case .resetToDefault: "reset"
        }
        return "\(scope.accessibilityID)-\(suffix)"
    }
}

extension SettingScope {
    /// The scope as a short localized word (the button's accessibility value; English stays the lowercase words UI tests read).
    var accessibilityValue: String {
        switch kind {
        case .user: String(localized: "user")
        case .shared: String(localized: "shared")
        case .override: String(localized: "override")
        case .default: String(localized: "default")
        }
    }

    /// The override line's action button id (`settings-scope-share-<key>` / `settings-scope-revert-<key>`).
    func lineActionID(_ action: SettingScopeAction) -> String {
        let key = self.key.rawValue.replacingOccurrences(of: ".", with: "-")
        return action == .shareThisValue ? "settings-scope-share-\(key)" : "settings-scope-revert-\(key)"
    }
}

/// A project setting's scope icon: opens the scope menu (`SettingScope.menuActions`); `perform` runs the chosen action.
struct ScopeButton: View {
    let scope: SettingScope
    let perform: (SettingScopeAction) -> Void

    var body: some View {
        let actions = scope.menuActions
        if actions.isEmpty {
            // Nothing to choose (a default with no inherited value): the icon alone, not a disabled (double-dimmed) menu.
            ScopeIcon(symbolName: scope.symbolName, tint: scope.tint, badge: scope.showsOverrideBadge)
                .frame(width: ScopeColumn.width)
                .help(scope.help)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(Text(verbatim: scope.accessibilityLabel))
                .accessibilityValue(Text(verbatim: scope.accessibilityValue))
                .accessibilityIdentifier(scope.accessibilityID)
                .id(scope.accessibilityValue + scope.help)
        } else {
            menu(actions)
        }
    }

    private func menu(_ actions: [SettingScopeAction]) -> some View {
        Menu {
            ForEach(actions, id: \.self) { action in
                if action == .resetToDefault, actions.count > 1 { Divider() }
                item(action)
            }
        } label: {
            ScopeIcon(symbolName: scope.symbolName, tint: scope.tint, badge: scope.showsOverrideBadge)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: ScopeColumn.width)
        .help(scope.help)
        .accessibilityLabel(Text(verbatim: scope.accessibilityLabel))
        .accessibilityValue(Text(verbatim: scope.accessibilityValue))
        .accessibilityIdentifier(scope.accessibilityID)
        // A grouped Form duplicates rows in the accessibility tree and the identified copy keeps its first label/value
        // (`ChangingValue`): a new view per scope keeps it current.
        .id(scope.accessibilityValue + scope.help)
    }

    @ViewBuilder private func item(_ action: SettingScopeAction) -> some View {
        switch action {
        case .useUser, .useShared:
            Toggle(isOn: Binding(get: { scope.isCurrent(action) }, set: { _ in perform(action) })) {
                Text(verbatim: action.title)
            }
            .accessibilityIdentifier(action.accessibilityID(in: scope))
        case .shareThisValue, .revertToShared, .resetToDefault:
            Button { perform(action) } label: { Text(verbatim: action.title) }
                .accessibilityIdentifier(action.accessibilityID(in: scope))
        }
    }
}

/// The scope symbol, with a small exclamation badge for an override.
private struct ScopeIcon: View {
    let symbolName: String
    let tint: SettingScope.Tint
    let badge: Bool

    var body: some View {
        Image(systemName: symbolName)
            .foregroundStyle(tint.color)
            .overlay(alignment: .topTrailing) {
                if badge {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(SettingScope.Tint.orange.color)
                        .offset(x: 4, y: -3)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The scope cell of a row the daemon stores on this host (name, default account, trust): a dimmed computer, no menu.
struct HostScopeCell: View {
    let id: String

    var body: some View {
        let row = SettingScope.hostRow
        Image(systemName: row.symbolName)
            .foregroundStyle(row.tint.color)
            .frame(width: ScopeColumn.width)
            .help(row.help)
            .accessibilityLabel(Text(verbatim: row.help))
            .accessibilityIdentifier(id)
    }
}

/// The scope cell of a row with no scope (a non-git project's repo rows, the path): keeps the column aligned.
struct EmptyScopeCell: View {
    var body: some View {
        Color.clear.frame(width: ScopeColumn.width, height: 1).accessibilityHidden(true)
    }
}

/// A project-setting row's trailing part: "needs trust" while a Shared value isn't applied, then the scope button
/// (an empty cell on a non-git project).
struct ScopeAccessory: View {
    let scope: SettingScope
    let perform: (SettingScopeAction) -> Void

    var body: some View {
        if scope.showsNeedsTrust {
            Text("needs trust")
                .font(.caption)
                .foregroundStyle(.statusWaitingText)
                .help(scope.help)
                .accessibilityIdentifier("\(scope.accessibilityID)-needs-trust")
        }
        if scope.showsScopeColumn {
            ScopeButton(scope: scope, perform: perform)
        } else {
            EmptyScopeCell()
        }
    }
}

/// The secondary line under an overriding row: "Overrides Shared: <value> · Share this value · Revert to Shared".
struct OverrideLine: View {
    let scope: SettingScope
    let perform: (SettingScopeAction) -> Void

    var body: some View {
        if let line = scope.overrideLine {
            HStack(spacing: Spacing.s) {
                Spacer(minLength: 0)
                Text(verbatim: line).foregroundStyle(.secondary)
                Text(verbatim: "·").foregroundStyle(.tertiary).accessibilityHidden(true)
                lineButton(.shareThisValue)
                Text(verbatim: "·").foregroundStyle(.tertiary).accessibilityHidden(true)
                lineButton(.revertToShared)
                EmptyScopeCell()
            }
            .font(.caption)
            .transition(.opacity)
        }
    }

    private func lineButton(_ action: SettingScopeAction) -> some View {
        Button { perform(action) } label: { Text(verbatim: action.title) }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .accessibilityIdentifier(scope.lineActionID(action))
    }
}
