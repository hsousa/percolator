import Foundation
import PercolatorClient
import PercolatorProtocol

/// The provider + account row of the settings menu (New Session, #1072): present = shown, so #900 can offer it on a
/// running session.
struct ComposerAccountRow {
    /// The submenu's accessibility id.
    let id: String
    let groups: [ProviderAccountGroup]
    let selection: ProviderAccountChoice
    let onSelect: @MainActor (ProviderAccountChoice) -> Void
    /// Opens the host's agent settings for a provider ("Add account…", "Set up <name>…"); nil offers neither.
    let onSetUp: (@MainActor (ProviderID) -> Void)?

    /// What the menu shows of it (the toolbar's equality).
    struct Shown: Equatable {
        var id: String
        var groups: [ProviderAccountGroup]
        var selection: ProviderAccountChoice
        var offersSetUp: Bool
    }

    var shown: Shown { Shown(id: id, groups: groups, selection: selection, offersSetUp: onSetUp != nil) }

    /// Why `group`'s provider can't run; nil while it can, or while the host has listed no provider at all (no flash).
    func unavailableReason(_ group: ProviderAccountGroup) -> String? {
        groups.contains(where: \.isListed) ? group.unavailableReason : nil
    }
}

/// One entry of the settings menu, as data: the platform menus only draw it.
struct SettingsMenuNode: Equatable {
    enum Kind: Equatable { case item, submenu, header, note, separator }

    enum Action: Equatable {
        case pick(ComposerToolbar.Field, AgentSettings)
        case account(ProviderAccountChoice)
        case setUp(ProviderID)
    }

    var kind: Kind
    var id: String?
    var title = ""
    /// Trailing grey text: a submenu's current value, a mode's description. The Mac menu puts it in the item's attributed
    /// title (after a tab), so a row found by its title (an account) keeps it nil.
    var badge: String?
    /// A second line (a model's description).
    var subtitle: String?
    var symbol: String?
    var icon: ProviderIcon?
    var isChecked = false
    var isEnabled = true
    var help: String?
    var action: Action?
    var children: [SettingsMenuNode] = []

    static let separator = SettingsMenuNode(kind: .separator)
}

/// The settings menu (#1072): the provider row (New Session), then Model ›, Effort › and Permissions ›, each showing its
/// current value; a missing list leaves its row out.
enum SettingsMenu {
    static func nodes(_ model: StatusBarModel, account: ComposerAccountRow?) -> [SettingsMenuNode] {
        var settings: [SettingsMenuNode] = []
        if model.showsModels {
            settings.append(submenu("status-model", String(localized: "Model", bundle: #bundle), model.modelLabel, models(model)))
        }
        if model.showsEffort {
            settings.append(submenu("status-effort", String(localized: "Effort", bundle: #bundle), model.effortLabel, efforts(model)))
        }
        if model.showsModes {
            settings.append(submenu("status-mode", String(localized: "Permissions", bundle: #bundle), model.modeLabel, modes(model)))
        }
        guard let account else { return settings }
        return [accountRow(account)] + (settings.isEmpty ? [] : [.separator] + settings)
    }

    private static func submenu(_ id: String, _ title: String, _ value: String, _ children: [SettingsMenuNode]) -> SettingsMenuNode {
        SettingsMenuNode(kind: .submenu, id: id, title: title, badge: value, children: children)
    }

    private static func models(_ model: StatusBarModel) -> [SettingsMenuNode] {
        func item(_ entry: ModelInfo) -> SettingsMenuNode {
            SettingsMenuNode(
                kind: .item, id: StatusBarModel.modelItemID(entry.value), title: entry.displayName, subtitle: entry.description,
                isChecked: model.checkedModel == entry.value, action: .pick(.model, model.pickModel(entry.value)))
        }
        var rows: [SettingsMenuNode] = []
        if let note = model.modelProblemNote {
            rows += [
                SettingsMenuNode(kind: .note, id: "status-model-problem", title: note, symbol: "exclamationmark.triangle.fill", isEnabled: false),
                .separator,
            ]
        }
        rows += model.primaryModels.map(item)
        if !model.otherModels.isEmpty {
            rows += [
                .separator,
                SettingsMenuNode(
                    kind: .submenu, id: "status-model-other", title: String(localized: "Other models", bundle: #bundle),
                    children: model.otherModels.map(item)),
            ]
        }
        return rows
    }

    private static func efforts(_ model: StatusBarModel) -> [SettingsMenuNode] {
        model.effortLevels.map { level in
            SettingsMenuNode(
                kind: .item, id: "status-effort-\(level)", title: StatusBarModel.effortLabel(level),
                isChecked: model.checkedEffort == level, action: .pick(.effort, model.pickEffort(level)))
        }
    }

    private static func modes(_ model: StatusBarModel) -> [SettingsMenuNode] {
        model.modes.map { mode in
            SettingsMenuNode(
                kind: .item, id: "status-mode-\(mode)", title: model.label(forMode: mode),
                badge: model.defaultMode == mode ? String(localized: "Default", bundle: #bundle) : model.modeDescription(mode),
                symbol: StatusBarModel.modeSymbol(mode), isChecked: model.checkedMode == mode,
                action: .pick(.mode, model.pickMode(mode)))
        }
    }

    /// "Claude · Personal ›": the accounts grouped by provider (an unavailable one's rows disabled, but the current pick,
    /// with the reason), a "Set up <name>…" per unavailable provider (#457), then "Add account…".
    private static func accountRow(_ account: ComposerAccountRow) -> SettingsMenuNode {
        let group = account.groups.first { $0.id == account.selection.provider }
        let row = group?.rows.first { $0.choice == account.selection }
        let provider = group.map { ProviderDisplay.name(for: $0.provider) }
        var rows: [SettingsMenuNode] = []
        for group in account.groups {
            if !rows.isEmpty { rows.append(.separator) }
            let name = ProviderDisplay.name(for: group.provider)
            let reason = account.unavailableReason(group)
            rows.append(SettingsMenuNode(
                kind: .header, title: reason == nil ? name : "\(name) (\(String(localized: "unavailable", bundle: #bundle)))",
                help: reason))
            rows += group.rows.map { accountItem($0, in: group, selection: account.selection, unavailable: reason) }
        }
        if account.onSetUp != nil {
            rows.append(.separator)
            rows += account.groups.filter { !$0.provider.available && $0.isListed }.map { group in
                SettingsMenuNode(
                    kind: .item, id: "\(account.id)-setup-\(group.id.rawValue)",
                    title: String(localized: "Set up \(ProviderDisplay.name(for: group.provider))…", bundle: #bundle),
                    help: group.unavailableReason, action: .setUp(group.id))
            }
            rows.append(SettingsMenuNode(
                kind: .item, id: "composer-add-account", title: String(localized: "Add account…", bundle: #bundle),
                action: .setUp(account.selection.provider)))
        }
        let reason = group.flatMap { account.unavailableReason($0) }
        return SettingsMenuNode(
            kind: .submenu, id: account.id, title: [provider, row?.title].compactMap(\.self).joined(separator: " · "),
            symbol: reason == nil ? nil : "exclamationmark.triangle.fill",
            icon: reason == nil ? group.map { ProviderIcon.icon(for: $0.provider) } : nil,
            help: reason, children: rows)
    }

    private static func accountItem(
        _ row: ProviderAccountGroup.Row, in group: ProviderAccountGroup, selection: ProviderAccountChoice, unavailable: String?
    ) -> SettingsMenuNode {
        let warning: String? = if row.isUnavailable {
            String(localized: "The account was removed", bundle: #bundle)
        } else if row.needsReauth {
            String(localized: "Needs sign-in again", bundle: #bundle)
        } else {
            nil
        }
        return SettingsMenuNode(
            kind: .item, id: "composer-account-\(row.id)", title: row.title, subtitle: row.caption,
            symbol: warning == nil ? nil : "exclamationmark.triangle.fill",
            icon: warning == nil ? ProviderIcon.icon(for: group.provider) : nil,
            isChecked: row.choice == selection, isEnabled: unavailable == nil || group.isSelectable(row, selection: selection),
            help: warning ?? unavailable, action: .account(row.choice))
    }
}
