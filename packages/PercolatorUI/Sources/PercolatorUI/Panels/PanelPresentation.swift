import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a panel tab's body shows (#1419; spec `docs/internals/panels.md`): pure, both apps draw from it.
public enum PanelBodyState: Equatable, Sendable {
    /// No view yet, or nothing printed and nothing wrong yet.
    case loading
    /// The daemon refused the tab (gone with its session): its message.
    case unavailable(String)
    /// A project panel waiting for the person's approval ("Approve to run").
    case approval(PanelApproval)
    /// Nothing can run: no such panel here, or it needs a newer Percolator.
    case problem(PanelProblem, message: String)
    /// The first run failed: nothing to keep.
    case failed(PanelRunError)
    /// The last good tree, with the last run's failure as a banner over it.
    case tree(PanelTree, banner: PanelRunError?)

    public static func of(phase: PanelTabModel.Phase, view: PanelView?) -> PanelBodyState {
        if case .unavailable(let message) = phase { return .unavailable(message) }
        guard let view else { return .loading }
        if let approval = view.approval { return .approval(approval) }
        if let problem = view.problem { return .problem(problem, message: view.error?.message ?? "") }
        if let tree = view.tree { return .tree(tree, banner: view.error) }
        if let error = view.error { return .failed(error) }
        return .loading
    }
}

/// Accessibility ids of panel views (spec "Ids"): from node ids, never titles; actions by position. A click goes with its
/// control's id, the key of its progress and failure in `PanelView.acts` (#1424): checks, cards and forms share the model's.
public enum PanelIDs {
    public static func toolbar(_ id: String) -> String { "panel-toolbar-\(id)" }
    public static func toolbarButton(_ index: Int) -> String { "panel-toolbar-button-\(index)" }
    public static func header(_ index: Int) -> String { "panel-header-\(index)" }
    public static func section(_ id: String) -> String { "panel-section-\(id)" }
    public static func row(_ id: String) -> String { "panel-row-\(id)" }
    public static func check(_ rowID: String) -> String { PanelTabModel.checkKey(rowID) }
    public static func tile(_ id: String) -> String { "panel-tile-\(id)" }
    public static func column(_ id: String) -> String { "panel-column-\(id)" }
    public static func card(_ id: String) -> String { PanelTabModel.cardKey(id) }
    /// A paged board's column picker (touch, compact width; #1423).
    public static let boardPicker = "panel-board-picker"
    public static func action(_ owner: String, _ index: Int) -> String { "panel-action-\(owner)-\(index)" }
    public static let detail = "panel-detail"
    public static let closeDetail = "panel-detail-close"
    public static let expandDetail = "panel-detail-expand"
    /// The bar's ⋯ menu.
    public static let moreDetail = "panel-detail-more"
    /// The room beside a wide list while no detail shows.
    public static let detailPlaceholder = "panel-detail-placeholder"
    /// `summary`: a list header's summary, apart from the selected row's detail.
    public static func detailField(_ index: Int, summary: Bool = false) -> String {
        summary ? "panel-header-field-\(index)" : "panel-detail-field-\(index)"
    }
    public static func detailAction(_ index: Int, summary: Bool = false) -> String { action(summary ? "header" : "detail", index) }
    public static func detailSection(_ id: String) -> String { "panel-detail-section-\(id)" }
    public static func detailEntry(_ id: String) -> String { "panel-detail-entry-\(id)" }
    /// The act key of a button in `owner`'s detail (a row's or card's id): its accessibility id names only its place, which
    /// the next item's button shares. nil = a body's or header's button, its id alone.
    public static func actKey(_ id: String, owner: String?) -> String { owner.map { "\(id)@\($0)" } ?? id }
    /// A detail's remote image (#1663): the loaded one, the box standing for it, and their buttons.
    public static func image(_ url: URL) -> String { "panel-image-\(url.absoluteString)" }
    public static func imagePlace(_ url: URL) -> String { "panel-image-place-\(url.absoluteString)" }
    public static func allowImages(_ host: String) -> String { "panel-image-allow-\(host)" }
    public static func retryImage(_ url: URL) -> String { "panel-image-retry-\(url.absoluteString)" }
    public static func playImage(_ url: URL) -> String { "panel-image-play-\(url.absoluteString)" }
    public static let empty = "panel-empty"
    public static let loading = "panel-loading"
    public static let error = "panel-error"
    public static let retry = "panel-retry"
    public static let unknown = "panel-unknown"
    public static let banner = "panel-run-error"
    public static let approve = "panel-approve"
    public static let remove = "panel-remove"
    public static func form(_ id: String) -> String { PanelTabModel.formKey(id) }
    public static func field(_ id: String) -> String { "panel-field-\(id)" }
    public static let submit = "panel-submit"
    public static let cancel = "panel-cancel"
    /// A date field's Clear button.
    public static func clearField(_ id: String) -> String { "panel-field-clear-\(id)" }

    /// A toolbar button's id: its own, else by position among the toolbar's items.
    /// `menu`: the id of the toolbar menu that holds it.
    public static func toolbarItem(_ action: PanelAction, at index: Int, menu: String? = nil) -> String {
        action.id.map(toolbar) ?? menu.map { "\(toolbar($0))-button-\(index)" } ?? toolbarButton(index)
    }
}

/// Words of panel rows and accessories: what is drawn and read aloud.
public enum PanelText {
    static var closeDetail: String { String(localized: "Close", bundle: #bundle) }
    static var discardTitle: String { String(localized: "Discard what you typed?", bundle: #bundle) }
    static var discard: String { String(localized: "Discard", bundle: #bundle) }
    static var keepEditing: String { String(localized: "Keep Editing", bundle: #bundle) }

    /// A failed click's words (#1424): help and accessibility value of the control that shows its mark.
    public static func actFailed(_ title: String, _ message: String) -> String {
        String(localized: "\(title) failed: \(message)", bundle: #bundle)
    }

    /// A date accessory's short relative text ("now", "5 m", "2 h", "3 d", "2 w", "4 mo", "1 y"); nil when unparseable.
    public static func shortRelative(_ iso: String, now: Date) -> String? {
        guard let date = PanelDate.parse(iso) else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        let minute = 60.0, hour = 3600.0, day = 86_400.0
        switch seconds {
        case ..<minute: return String(localized: "now", bundle: #bundle)
        case ..<hour: return String(localized: "\(Int(seconds / minute)) m", bundle: #bundle)
        case ..<day: return String(localized: "\(Int(seconds / hour)) h", bundle: #bundle)
        case ..<(7 * day): return String(localized: "\(Int(seconds / day)) d", bundle: #bundle)
        case ..<(30 * day): return String(localized: "\(Int(seconds / (7 * day))) w", bundle: #bundle)
        case ..<(365 * day): return String(localized: "\(Int(seconds / (30 * day))) mo", bundle: #bundle)
        default: return String(localized: "\(Int(seconds / (365 * day))) y", bundle: #bundle)
        }
    }

    /// A date's absolute text (help, detail fields with `format: date`); the raw text when unparseable.
    public static func absolute(_ iso: String) -> String {
        PanelDate.parse(iso).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? iso
    }

    /// An accessory as text (drawn for text/date/count, spoken for all); nil for an unknown kind.
    public static func accessory(_ accessory: PanelAccessory, now: Date) -> String? {
        switch accessory {
        case .text(let text): text
        case .date(let iso): shortRelative(iso, now: now) ?? iso
        case .count(let count, _): "\(count)"
        case .symbol(_, let label): label
        case .progress(let value?): value.formatted(.percent.precision(.fractionLength(0)))
        case .progress(nil): String(localized: "In progress", bundle: #bundle)
        case .unknown: nil
        }
    }

    /// A row's accessibility label: title, subtitle, badges, accessories in order (spec "Accessibility").
    public static func rowLabel(_ row: PanelRow, now: Date) -> String {
        var parts = [row.title]
        if let subtitle = row.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let body = row.body, !body.isEmpty { parts.append(body) }
        parts += (row.badges ?? []).map(\.text)
        parts += (row.accessories ?? []).compactMap { accessory($0, now: now) }
        return parts.joined(separator: ", ")
    }

    /// A row's accessibility value: selected, its disclosure and level (`outline`), then its actions' status.
    static func rowValue(selected: Bool, status: PanelRowStatus?, outline: PanelOutlineRow? = nil) -> String {
        var parts: [String] = []
        if let outline {
            parts.append(outlineValue(outline, selected: selected))
        } else if selected {
            parts.append(String(localized: "Selected", bundle: #bundle))
        }
        switch status {
        case .busy: parts.append(String(localized: "In progress", bundle: #bundle))
        case .failed(let message): parts.append(message)
        case nil: break
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// A toolbar button's title acting on a multi selection: "Label 3" (spec "Multi selection").
    public static func toolbarTitle(_ title: String, selected: Int, multi: Bool) -> String {
        guard multi, selected > 0 else { return title }
        return "\(title) \(selected)"
    }

    /// A toolbar menu's title where only words show how many of its filters are active (#1656): "Filter (2)".
    public static func menuTitle(_ title: String, active: Int) -> String { active > 0 ? "\(title) (\(active))" : title }

    /// A menu's accessibility value; empty with no filter active.
    public static func activeFilters(_ count: Int) -> String {
        switch count {
        case ..<1: ""
        case 1: String(localized: "1 filter active", bundle: #bundle)
        default: String(localized: "\(count) filters active", bundle: #bundle)
        }
    }

    /// The "+N" overflow badge's help: the folded badges' texts.
    public static func overflowHelp(_ badges: [PanelBadge], shown: Int) -> String {
        badges.dropFirst(shown).map(\.text).joined(separator: ", ")
    }
}

/// Which toolbar items fold into the trailing "…" menu when the bar is narrow (spec "Toolbar"): from the end, the primary
/// button and search last. The first spacer (#1494) sends the controls after it to the trailing edge; spacers never fold.
public enum PanelToolbarFold {
    /// One way to draw the bar; the first that fits does. `isTight`: prominent pickers truncate their title.
    public struct Step: Hashable, Sendable {
        public let folded: Int
        public let isTight: Bool
    }

    /// The ways to draw the bar, widest first: items fold until only late ones are left, then a prominent picker truncates,
    /// then the late ones fold (#1656).
    public static func steps(_ items: [PanelToolbarItem]) -> [Step] {
        let order = foldOrder(items)
        let early = order.count { !isLate(items[$0]) }
        guard items.contains(where: isProminent) else { return (0...order.count).map { Step(folded: $0, isTight: false) } }
        return (0...early).map { Step(folded: $0, isTight: false) } + (early...order.count).map { Step(folded: $0, isTight: true) }
    }

    /// A menu's items in runs of filters (those with a default) and others, by index; placeholders left out.
    public static func menuSections(_ menu: PanelToolbarMenu) -> [[Int]] {
        var sections: [[Int]] = []
        for index in menu.items.indices {
            if case .unknown = menu.items[index] { continue }
            if let last = sections.last?.last, isFilter(menu.items[last]) == isFilter(menu.items[index]) {
                sections[sections.count - 1].append(index)
            } else {
                sections.append([index])
            }
        }
        return sections
    }

    /// Whether a control says which value filters nothing, so a menu holding it offers Clear Filters.
    public static func isFilter(_ item: PanelToolbarItem) -> Bool {
        switch item {
        case .picker(let choice): choice.default != nil
        case .toggle(let toggle): toggle.default != nil
        case .segmented, .search, .button, .spacer, .menu, .unknown: false
        }
    }

    /// A picker's options by heading: neighbours of one section together, in order.
    public static func optionSections(_ options: [PanelOption]) -> [PanelOptionSection] {
        var sections: [PanelOptionSection] = []
        for option in options {
            if let last = sections.last, last.title == option.section {
                sections[sections.count - 1].options.append(option)
            } else {
                sections.append(PanelOptionSection(id: sections.count, title: option.section, options: [option]))
            }
        }
        return sections
    }

    public static func isProminent(_ item: PanelToolbarItem) -> Bool {
        if case .picker(let choice) = item { return choice.prominent == true }
        return false
    }

    /// Whether the toolbar draws in the panel: it has items and, on iPhone (`compactInline`), some stay inline.
    public static func draws(items: [PanelToolbarItem]?, compactInline: [Int]?) -> Bool {
        guard let items, !items.isEmpty else { return false }
        return compactInline?.isEmpty != true
    }

    /// The order items fold in: indices of `items` (spacers left out), first folded first.
    public static func foldOrder(_ items: [PanelToolbarItem]) -> [Int] {
        let foldable = items.indices.filter { items[$0] != .spacer }
        let late = foldable.filter { isLate(items[$0]) }
        let early = foldable.filter { !isLate(items[$0]) }
        return early.reversed() + late.reversed()
    }

    /// Where each item draws when `folded` of them fold: before the first spacer, after it, in the menu, or as the
    /// primary button (last, wherever it stands).
    public static func layout(_ items: [PanelToolbarItem], folding folded: Int) -> PanelToolbarLayout {
        let split = split(items, folding: folded)
        let spacer = items.firstIndex(of: .spacer) ?? items.endIndex
        let bar = split.shown.filter { !isPrimary(items[$0]) }
        return PanelToolbarLayout(
            leading: bar.filter { $0 < spacer }, trailing: bar.filter { $0 > spacer }, menu: split.menu,
            primary: split.shown.filter { isPrimary(items[$0]) })
    }

    /// The items kept in the bar when `folded` of them fold, and those in the menu (both in toolbar order, no spacers).
    public static func split(_ items: [PanelToolbarItem], folding folded: Int) -> (shown: [Int], menu: [Int]) {
        let order = foldOrder(items)
        let gone = Set(order.prefix(max(0, folded)))
        let foldable = order.sorted()
        return (foldable.filter { !gone.contains($0) }, foldable.filter { gone.contains($0) })
    }

    /// The trailing primary button: drawn last in the bar whatever its position.
    public static func isPrimary(_ item: PanelToolbarItem) -> Bool {
        if case .button(let action) = item { return action.style == .primary }
        return false
    }

    /// A compact (iPhone) toolbar's parts (spec "Toolbar", iPhone).
    /// Segmented, prominent pickers (and unknown placeholders) stay in the panel; the first search, the first primary button
    /// and the first menu with a symbol (#1656) go to the navigation bar; the rest, a second search or primary included, to its ⋯ menu; spacers nowhere.
    public static func compact(_ items: [PanelToolbarItem]) -> PanelCompactToolbar {
        var result = PanelCompactToolbar(inline: [], search: nil, primary: nil, menu: [])
        for (index, item) in items.enumerated() {
            switch item {
            case .spacer: continue
            case .segmented, .unknown: result.inline.append(index)
            case .picker where isProminent(item): result.inline.append(index)
            case .menu(let menu) where result.filter == nil && menu.symbol != nil: result.filter = index
            case .search where result.search == nil: result.search = index
            case .button where result.primary == nil && isPrimary(item): result.primary = index
            default: result.menu.append(index)
            }
        }
        return result
    }

    private static func isLate(_ item: PanelToolbarItem) -> Bool {
        if case .search = item { return true }
        return isPrimary(item) || isProminent(item)
    }
}

/// Options of a toolbar picker listed under one heading (nil: none).
public struct PanelOptionSection: Equatable, Sendable, Identifiable {
    public let id: Int
    public let title: String?
    public var options: [PanelOption]
}

/// A regular-width toolbar's parts (#1494): indices into the tree's toolbar items by where each draws, in toolbar order.
public struct PanelToolbarLayout: Equatable, Sendable {
    /// From the leading edge: the items before the first spacer.
    public var leading: [Int]
    /// At the trailing edge, before the "…" menu: the items after the first spacer.
    public var trailing: [Int]
    /// The "…" menu.
    public var menu: [Int]
    /// The primary buttons, last.
    public var primary: [Int]

    public init(leading: [Int], trailing: [Int], menu: [Int], primary: [Int]) {
        self.leading = leading
        self.trailing = trailing
        self.menu = menu
        self.primary = primary
    }
}

/// A compact (iPhone) toolbar (#1422): indices into the tree's toolbar items by where each draws.
public struct PanelCompactToolbar: Equatable, Sendable {
    /// In the panel, on top: segmented controls and prominent pickers (and unknown items' placeholders).
    public var inline: [Int]
    /// The navigation bar's search field.
    public var search: Int?
    /// The navigation bar's trailing button.
    public var primary: Int?
    /// The menu with a button of its own beside ⋯.
    public var filter: Int?
    /// The navigation bar's ⋯ menu, in toolbar order.
    public var menu: [Int]

    public init(inline: [Int], search: Int?, primary: Int?, filter: Int? = nil, menu: [Int]) {
        self.inline = inline
        self.search = search
        self.primary = primary
        self.filter = filter
        self.menu = menu
    }
}

/// Where a list or board shows the selected row's or card's detail (spec "Detail").
public enum PanelDetailPlacement: Equatable, Sendable {
    /// Beside a wide list, whose room it keeps while nothing is selected.
    case split
    /// A card floating over a wide board's trailing side.
    case trailing
    /// A card floating over the whole content (a narrow Mac region, an expanded trailing card).
    case covering
    /// A system sheet (iPhone, a narrow iPad pane).
    case sheet

    public var floats: Bool { self == .trailing || self == .covering }
}

/// What a tap on a touch list row does (spec "Click and tap").
public enum PanelRowTap: Equatable, Sendable {
    /// Selects the row (showing its detail, in a sheet or beside).
    case select
    /// Runs the row's action at this index.
    case run(index: Int)
    case none
}

/// List rules a renderer follows: the row a click or keyboard acts on (spec "Click and tap", "Keyboard").
public enum PanelListRules {
    /// Whether a detail section's entries are built as they scroll into view (#1661). Not a few: a Markdown entry built in
    /// the middle of a scroll drops frames, all of them at once only slow the opening. Many would slow it too much.
    static func buildsLazily(entries: Int) -> Bool { entries > 30 }

    /// Whether a pane has room for a detail beside its list or over its board's trailing side.
    public static func isWide(_ width: CGFloat, board: Bool, geometry: PanelGeometry) -> Bool {
        width >= (board ? geometry.detailSplitMinWidth : geometry.listSplitMinWidth)
    }

    /// From `listSplitMinWidth` beside a list, from `detailSplitMinWidth` over a board's trailing side (all of it while
    /// `expanded`); narrower, a sheet on touch and a covering card on the Mac. A board in `pages` (an iPhone, however wide)
    /// has one column, nothing to show beside a card: a sheet.
    public static func detailPlacement(
        wide: Bool, board: Bool, pages: Bool = false, expanded: Bool = false, geometry: PanelGeometry
    ) -> PanelDetailPlacement {
        if board && pages { return .sheet }
        guard wide else {
            return geometry.rowActions == .swipe ? .sheet : .covering
        }
        guard board else { return .split }
        return expanded ? .covering : .trailing
    }

    /// Whether running `action` itself opens a tab in the session (a callback's `then` is known only from the
    /// answer, `PanelActed.openedTab`).
    static func opensTab(_ action: PanelAction) -> Bool {
        action.form == nil && ["open.url", "open.file", "panel.open", "terminal.run"].contains(action.action?.verb)
    }

    /// Whether a wide list keeps room for a detail while none shows: any of its rows, nested ones too, has one.
    public static func keepsDetailRoom(_ list: PanelList) -> Bool {
        list.allRows.contains(where: hasDetail)
    }

    /// A row shows a detail: its own, or one asked for on selection.
    public static func hasDetail(_ row: PanelRow) -> Bool {
        row.detail != nil || row.lazyDetail == true
    }

    /// A touch tap outside edit mode (spec "Click and tap"): a row with a detail shows it; one without runs its
    /// first enabled action (touch has no double-click), else on a wide pane it only selects (as a click). A disabled
    /// row does nothing.
    public static func tap(on row: PanelRow, placement: PanelDetailPlacement) -> PanelRowTap {
        guard row.disabled != true else { return .none }
        if hasDetail(row) { return .select }
        if let (_, index) = primaryAction(of: row) { return .run(index: index) }
        return placement == .sheet ? .none : .select
    }

    /// The rows a detail's action acts on: the one row it shows; none for a list header's summary or a multi-selection.
    public static func detailActionRows(selection: Set<String>, summary: Bool) -> [String]? {
        !summary && selection.count == 1 ? Array(selection) : nil
    }

    /// The rows in drawn order (collapsed sections' rows left out).
    public static func visibleRows(_ sections: [PanelSection], isCollapsed: (PanelSection) -> Bool) -> [PanelRow] {
        sections.filter { !isCollapsed($0) }.flatMap(\.rows)
    }

    /// The row whose detail shows: the one selected row (single or multi with one), else none.
    public static func detailRow(selection: Set<String>, in rows: [PanelRow]) -> PanelRow? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return rows.first { $0.id == id }
    }

    /// The first action ↵ or a double-click runs: the row's first enabled one.
    public static func primaryAction(of row: PanelRow) -> (action: PanelAction, index: Int)? {
        guard row.disabled != true, let actions = row.actions,
              let index = actions.firstIndex(where: { $0.disabled != true }) else { return nil }
        return (actions[index], index)
    }

    /// The rows whose actions a context menu on `ids` offers, in drawn order: enabled ones with actions.
    public static func menuRows(_ ids: Set<String>, in rows: [PanelRow]) -> [PanelRow] {
        rows.filter { ids.contains($0.id) && $0.disabled != true && $0.actions?.isEmpty == false }
    }

    /// The destructive action ⌘⌫ asks for (always through its confirmation).
    public static func destructiveAction(of row: PanelRow) -> (action: PanelAction, index: Int)? {
        guard row.disabled != true, let actions = row.actions,
              let index = actions.firstIndex(where: { $0.style == .destructive && $0.disabled != true }) else { return nil }
        return (actions[index], index)
    }

    /// The most badges that could ever fit a line, however many the program sent: a row builds no more. Always one.
    public static func badgeLimit(count: Int, width: CGFloat, geometry: PanelGeometry) -> Int {
        let narrowest = geometry.badgeHorizontalPadding * 2 + Spacing.xs
        return min(count, max(1, Int(width / narrowest)))
    }

    /// How many badges a row draws whole, most first: the first count that fits its line wins and "+N" takes the rest
    /// (`overflow(shown)`: that badge's width). A subtitle keeps `subtitleMinWidth`, or its own width when shorter;
    /// without one, one badge always draws (a bare "+N" says nothing). `badges`: the widths up to `badgeLimit`.
    static func badgesShown(
        of count: Int, badges: [CGFloat], overflow: (Int) -> CGFloat, subtitle: CGFloat?, width: CGFloat, geometry: PanelGeometry
    ) -> Int {
        let least = subtitle.map { min($0, geometry.subtitleMinWidth) + Spacing.s } ?? 0
        let fewest = subtitle == nil ? 1 : 0
        var shown = min(count, badges.count)
        // Rounding: a line given exactly its own width fits.
        while shown > fewest, least + badgesWidth(badges, shown: shown, of: count, overflow: overflow) > width + 0.01 { shown -= 1 }
        return shown
    }

    /// The width of a line's first `shown` badges and its "+N".
    static func badgesWidth(_ badges: [CGFloat], shown: Int, of count: Int, overflow: (Int) -> CGFloat) -> CGFloat {
        let drawn = badges.prefix(shown) + (shown < count ? [overflow(shown)] : [])
        return drawn.reduce(0, +) + Spacing.xs * CGFloat(max(0, drawn.count - 1))
    }

    /// A stacked row's first-line date accessory and the rest (spec "Layout by row width").
    public static func stackedAccessories(_ accessories: [PanelAccessory]) -> (date: PanelAccessory?, rest: [PanelAccessory]) {
        guard let index = accessories.firstIndex(where: { if case .date = $0 { true } else { false } }) else { return (nil, accessories) }
        var rest = accessories
        let date = rest.remove(at: index)
        return (date, rest)
    }
}

/// How the tab's badge reads on its tab (spec "Root badge"): count style, capped at "99+".
public enum PanelTabBadge {
    public static func text(_ badge: PanelBadge) -> String {
        guard let count = Int(badge.text), count > 99 else { return badge.text }
        return "99+"
    }
}

/// What a list row's trailing mark says about its actions (#1488): they have no buttons on the row to say it.
public enum PanelRowStatus: Equatable, Sendable {
    case busy
    /// The failed action's title and reason (`PanelText.actFailed`).
    case failed(String)
}

/// Which failed click a row or tile marks (#1424): its check's, else its card move's, else its first failed action's.
@MainActor
public enum PanelActMarks {
    /// A list row's mark: a running action, else its first failed one. Its check marks itself.
    public static func rowStatus(_ row: PanelRow, in model: PanelTabModel, keys: PanelActionKeys = PanelActionKeys()) -> PanelRowStatus? {
        let actions = Array((row.actions ?? []).enumerated())
        if actions.contains(where: { model.isBusy(keys.action(row, $0.offset)) }) { return .busy }
        return actions.lazy.compactMap { index, action in
            model.actFailure(keys.action(row, index)).map { .failed(PanelText.actFailed(action.title, $0)) }
        }.first
    }

    public static func failure(of id: String, actions: Int, in model: PanelTabModel) -> String? {
        let keys = [PanelIDs.check(id), PanelIDs.card(id)] + (0..<actions).map { PanelIDs.action(id, $0) }
        return keys.lazy.compactMap { model.actFailure($0) }.first
    }
}
