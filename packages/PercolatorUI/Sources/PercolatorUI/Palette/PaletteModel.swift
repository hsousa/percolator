import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// A shown row: the item and how the query matched it (offsets of its title to emphasise).
public struct PaletteRow: Identifiable, Sendable {
    public let item: PaletteItem
    public let match: PaletteMatch
    public var id: String { item.id }
}

/// A shown section and its rows (never empty).
public struct PaletteResultSection: Identifiable, Sendable {
    public let section: PaletteSection
    public let rows: [PaletteRow]
    public var id: String { section.id }
}

/// One plugin asked on one host.
private struct PaletteSearchJob: Sendable {
    let plugin: any PalettePlugin
    let host: HostRef
}

/// The keys the palette handles; the renderer sends ⌫ only when the field is empty (`backspaceOnEmpty`).
public enum PaletteKey: Sendable {
    case up, down, enter, commandEnter, tab, shiftTab, optionTab, backspaceOnEmpty, escape, commandK
    /// Add Project's browser (#916): ⌘↑ enclosing folder, ⌘↓ open the selected one, ⌘[ / ⌘] history. Nothing elsewhere.
    case commandUp, commandDown, historyBack, historyForward
}

/// The ⌘K list of the selected row's actions (New Session: its options, #866), filtered by the field.
public struct PaletteActionList: Sendable {
    /// What the actions act on: the row, or the page's own item.
    let item: PaletteItem
    public var itemID: String { item.id }
    /// The list's title (the row's, or the page's).
    public var title: String { item.title }
    public internal(set) var query: String
    public internal(set) var actions: [PaletteAction]
    public internal(set) var selected: Int
    /// The levels this step was opened from, outermost first (each with no parents of its own): Esc steps back.
    var parents: [PaletteActionList] = []

    init(item: PaletteItem) {
        self.item = item
        query = ""
        actions = item.actions
        selected = 0
    }

    /// The step a list `page` shows inside the menu: its pickable rows as actions (a row with none can't be chosen).
    func opening(_ page: PalettePage) -> PaletteActionList? {
        guard case .list(let items) = page.content else { return nil }
        let rows = items.compactMap { row in
            row.actions.first.map {
                PaletteAction(
                    id: row.id, title: row.title, symbol: row.symbol, effect: $0.effect, subtitle: row.subtitle,
                    providerIcon: row.providerIcon, isChecked: row.isChecked, projectMark: row.projectMark)
            }
        }
        var step = PaletteActionList(item: PaletteItem(id: page.id, title: page.title, section: page.id, actions: rows))
        var base = self
        base.parents = []
        step.parents = parents + [base]
        return step
    }

    /// A step's rows are picks, not a row's actions: no ↵ / ⌘↵ keycaps or primary-actions divider.
    public var isStep: Bool { !parents.isEmpty }

    /// The level this step was opened from, as it was left.
    var steppedBack: PaletteActionList? {
        guard var parent = parents.last else { return nil }
        parent.parents = Array(parents.dropLast())
        return parent
    }
}

/// The footer's hints: the selected row's ↵ and ⌘↵ actions.
public struct PaletteFooter: Sendable {
    public let primary: PaletteAction?
    public let secondary: PaletteAction?
}

/// The palette's state and keyboard behaviour, platform-free: the root's fixed sections (instant ones first, async
/// ones filling in below, debounced and cancelled per keystroke, never moving the selection), ⇥ scopes, the host
/// scope, pushed pages, the ⌘K action list. A renderer draws it and sends `PaletteKey`s.
@MainActor @Observable public final class PaletteModel {
    /// The Recent section's most rows.
    public static let maxRecentRows = 5

    public private(set) var context: PaletteContext
    /// A host's icon cache (image icons on project rows); set by the app that opens the palette.
    @ObservationIgnored public var projectIcons: PaletteProjectIcons = .none
    /// The text of the root, scope or pushed list (not the action list's: `fieldText`).
    public var query = "" { didSet { if query != oldValue { refresh(resettingSelection: true) } } }
    public private(set) var scope: PaletteScope? {
        // The destination lives with its chip (#1428): out of the scope that shows it, rows open in Auto again.
        didSet {
            context.scope = scope?.id
            if scope?.id != oldValue?.id {
                rootsInScope = false
                pickedDestination = false
            }
            if oldValue?.cyclesDestination == true, scope?.cyclesDestination != true { context.destination = .auto }
        }
    }
    /// Opened inside `scope` (⌘T, ⌘F): Esc there closes the palette. Off once that scope is left (⌫): one entered from the
    /// root goes back to it.
    @ObservationIgnored private var rootsInScope = false
    /// The destination was changed here (`cycleDestination`), not just preset.
    private var pickedDestination = false
    public private(set) var pages: [PalettePage] = []
    public private(set) var sections: [PaletteResultSection] = []
    public var selectedID: String?
    public private(set) var actionList: PaletteActionList?
    /// The shown form's values by field id.
    public var formValues: [String: String] = [:] {
        didSet {
            guard formValues != oldValue else { return }
            formError = nil
            // A placeholder answers the values it was asked for: gone with the next edit, asked again once it settles.
            formPlaceholders = [:]
            suggestForm()
        }
    }
    /// The shown form's placeholders by field id (`PaletteForm.suggest`), for the values now.
    public private(set) var formPlaceholders: [String: String] = [:]
    /// The values and placeholders the shown form's closures read.
    public var formInput: PaletteFormValues { PaletteFormValues(values: formValues, placeholders: formPlaceholders) }
    /// The shown form's fields for the values now (a conditional field follows another's value).
    public var visibleFormFields: [PaletteFormField] { form?.visibleFields(for: formValues) ?? [] }
    /// The shown form's inline problems and whether it can be submitted, for the values now.
    public var formValidation: PaletteFormValidation { form?.validate(formInput) ?? .valid }
    public private(set) var formError: String?
    /// The shown form's focused field id (⇥ / ⇧⇥ move it; the view mirrors it).
    public var formFocus: String?
    public private(set) var isSubmitting = false
    /// Async sections are being asked (debounce included).
    public private(set) var isSearching = false

    /// Closes the panel; called once per close.
    @ObservationIgnored public var onClose: (() -> Void)?
    /// A root row was picked (its id; a pushed step's row counts as the root row that pushed it, once it ran): the
    /// host counts usage.
    @ObservationIgnored public var onUsed: ((String) -> Void)?

    @ObservationIgnored private let plugins: [any PalettePlugin]
    @ObservationIgnored private let usage: [String: Double]
    /// Recent picks' item ids, most recent first.
    @ObservationIgnored private let recents: [String]
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var suggestion: Task<Void, Never>?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Async rows in arrival order (each batch in its plugin's order): later batches never go above shown rows.
    @ObservationIgnored private var asyncRows: [PaletteRow] = []
    /// The query each pushed page replaced, restored on pop.
    @ObservationIgnored private var savedQueries: [String] = []
    /// What the form under each pushed page held, put back on pop (#1725).
    @ObservationIgnored private var savedForms: [(values: [String: String], focus: String?)] = []
    /// The root shows a plugin's own query syntax rows (`directSection`): no daemon is asked.
    @ObservationIgnored private var showsDirect = false
    /// The root row whose action pushed the shown pages: the pick `onUsed` reports once a page row runs or a form
    /// submits (page rows aren't root rows; a push backed out of is no pick).
    @ObservationIgnored private var pushedFrom: String?
    /// Opened on a page (⌘N's New Session, #866): that page is the bottom, backing out of it closes the palette (a touch
    /// host's navigation stack roots there, #1083).
    public let opensOnPage: Bool

    public init(
        plugins: [any PalettePlugin], context: PaletteContext, usage: [String: Double] = [:], recents: [String] = [],
        clock: any Clock<Duration> = ContinuousClock(), debounce: Duration = .milliseconds(150), page opening: PalettePage? = nil, scope: String? = nil
    ) {
        self.plugins = plugins
        self.context = context
        self.usage = usage
        self.recents = recents
        self.clock = clock
        self.debounce = debounce
        opensOnPage = opening != nil
        if let opening {
            pages = [opening]
            savedQueries = [""]
            savedForms = [([:], nil)]
            loadForm()
        }
        self.scope = scope.flatMap { id in plugins.flatMap(\.scopes).first { $0.id == id } }
        self.context.scope = self.scope?.id
        rootsInScope = self.scope != nil
        refresh(resettingSelection: true)
        prepare()
    }

    /// Each plugin's `prepare`, once: a plugin whose items changed rebuilds the shown rows (the selection stays unless it
    /// went). Cancelled by `close`.
    private func prepare() {
        let plugins = plugins, context = context
        preparing = Task { [weak self] in
            await withTaskGroup(of: Bool.self) { group in
                for plugin in plugins { group.addTask { await plugin.prepare(in: context) } }
                for await changed in group where changed {
                    guard let self, !Task.isCancelled else { return }
                    self.rebuild()
                    if self.selectedRow == nil { self.selectedID = self.rows.first?.id }
                }
            }
        }
    }

    // MARK: Derived

    public var rows: [PaletteRow] { sections.flatMap(\.rows) }
    public var page: PalettePage? { pages.last }
    public var hostScope: PaletteHostScope { context.hostScope }

    public var selectedRow: PaletteRow? { selectedID.flatMap { id in rows.first { $0.id == id } } }

    /// What the field edits: the action list's filter while it shows, else `query`.
    public var fieldText: String {
        get { actionList?.query ?? query }
        set {
            guard var list = actionList else { query = newValue; return }
            list.query = newValue
            list.actions = PaletteMatcher.ranked(list.item.actions, query: newValue, keywords: \.searchKeywords, title: \.title).map(\.element)
            list.selected = 0
            actionList = list
        }
    }

    /// The scope chip and pushed pages' titles, outermost first.
    public var breadcrumb: [String] { (scope.map { [$0.title] } ?? []) + pages.map(\.title) }

    public var footer: PaletteFooter {
        let actions = selectedRow?.item.actions ?? []
        return PaletteFooter(primary: actions.first, secondary: actions.dropFirst().first)
    }

    /// The host scope's name: a host's, or nil for All hosts.
    public var hostScopeTitle: String? {
        guard case .host(let ref) = context.hostScope else { return nil }
        return context.hosts.first { $0.ref == ref }?.name
    }

    public var form: PaletteForm? {
        guard case .form(let form)? = page?.content else { return nil }
        return form
    }

    /// The shown New Session page's draft.
    public var newSession: NewSessionDraft? {
        guard case .newSession(let draft)? = page?.content else { return nil }
        return draft
    }

    /// The shown Add Project page's draft (#916).
    public var addProject: AddProjectDraft? {
        guard case .addProject(let draft)? = page?.content else { return nil }
        return draft
    }

    /// The shown location picker (#1725).
    public var location: LocationPickerModel? {
        guard case .location(let picker)? = page?.content else { return nil }
        return picker
    }

    /// The shown page's folder browser: it takes the arrows and the folder keys.
    private var browser: HostBrowserModel? { addProject?.shownBrowser ?? location?.browser }

    /// The page has neither the palette's own field nor its rows.
    public var hidesField: Bool { form != nil || newSession != nil || addProject != nil || location != nil }

    /// ↵ or Choose on the location picker: hands the folder over and goes back to the form; stays on a refusal.
    public func chooseLocation() {
        guard let picker = location else { return }
        Task { await picker.choose { if location === picker { _ = back() } } }
    }

    // MARK: Keys

    /// Handles `key`; false = it did nothing (the renderer may let the field have it).
    @discardableResult public func handle(_ key: PaletteKey) -> Bool {
        if actionList != nil { return handleInActionList(key) }
        switch key {
        case .up, .down:
            if let browser {
                browser.moveSelection(by: key == .up ? -1 : 1)
                return true
            }
            let ids = rows.map(\.id)
            guard !ids.isEmpty else { return false }
            let current = selectedID.flatMap { ids.firstIndex(of: $0) } ?? 0
            selectedID = ids[SlashPopoverRules.moved(current, by: key == .up ? -1 : 1, count: ids.count)]
            return true
        case .enter:
            if let form { return submit(form) }
            if newSession != nil { return false }
            if let draft = addProject {
                Task { await draft.commit() }
                return true
            }
            if location != nil {
                chooseLocation()
                return true
            }
            guard let row = selectedRow, let action = row.item.actions.first else { return false }
            perform(action, of: row.item)
            return true
        case .commandEnter:
            guard let row = selectedRow, row.item.actions.count > 1 else { return false }
            perform(row.item.actions[1], of: row.item)
            return true
        case .tab:
            if form != nil { return moveFormFocus(by: 1) }
            if page == nil, scope?.cyclesDestination == true { return cycleDestination() }
            guard page == nil, scope == nil, let row = selectedRow,
                  let target = allScopes.first(where: { $0.sections.contains(row.item.section) }) else { return false }
            enter(target)
            return true
        case .shiftTab:
            return form != nil && moveFormFocus(by: -1)
        case .optionTab:
            return cycleHostScope()
        case .backspaceOnEmpty:
            return addProject == nil && location == nil && back()
        case .commandUp, .commandDown, .historyBack, .historyForward:
            return handleBrowserKey(key)
        case .escape:
            if (page == nil && rootsInScope) || !back() { close() }
            return true
        case .commandK:
            // New Session has no rows: ⌘K lists its options (project, workspace, provider, model…), each a step.
            if let draft = newSession {
                actionList = PaletteActionList(item: draft.optionsItem)
                return true
            }
            guard let row = selectedRow, !row.item.actions.isEmpty else { return false }
            actionList = PaletteActionList(item: row.item)
            return true
        }
    }

    /// The folder browser's keys; false on a page without one.
    private func handleBrowserKey(_ key: PaletteKey) -> Bool {
        guard let browser else { return false }
        Task {
            switch key {
            case .commandUp: await browser.openEnclosing()
            case .commandDown: await browser.openSelected()
            case .historyBack: await browser.goBack()
            default: await browser.goForward()
            }
        }
        return true
    }

    private func handleInActionList(_ key: PaletteKey) -> Bool {
        guard var list = actionList else { return false }
        switch key {
        case .up, .down:
            guard !list.actions.isEmpty else { return true }
            list.selected = SlashPopoverRules.moved(list.selected, by: key == .up ? -1 : 1, count: list.actions.count)
            actionList = list
        case .enter:
            performAction(at: list.selected)
        case .escape, .backspaceOnEmpty:
            actionList = list.steppedBack
        case .commandK:
            actionList = nil
        case .commandEnter, .tab, .shiftTab, .optionTab, .commandUp, .commandDown, .historyBack, .historyForward:
            break
        }
        return true
    }

    /// Runs the action list's action at `index` (↵ or a click); false when no list shows or it has no such action. A list
    /// step opens inside the menu, a pick on one applies and closes the menu; other pushes go to the palette (#904).
    @discardableResult public func performAction(at index: Int) -> Bool {
        guard let list = actionList, list.actions.indices.contains(index) else { return false }
        let action = list.actions[index]
        switch action.effect {
        case .push(let page):
            if let step = list.opening(page) { actionList = step; return true }
        case .pushPage(let make):
            if let page = make(), let step = list.opening(page) {
                actionList = step
                return true
            }
        case .apply(let apply):
            actionList = nil
            apply()
            return true
        default:
            break
        }
        actionList = nil
        perform(action, of: list.item)
        return true
    }

    /// Back one level: the action list, a pushed page, then the scope. False at the root (and on the page it opened on).
    private func back() -> Bool {
        if !pages.isEmpty, !(opensOnPage && pages.count == 1) {
            pages.removeLast()
            if pages.isEmpty { pushedFrom = nil }
            formError = nil
            isSubmitting = false
            loadForm(savedForms.popLast())
            let restored = savedQueries.popLast() ?? ""
            if restored == query { refresh(resettingSelection: true) } else { query = restored }
            return true
        }
        if scope != nil {
            scope = nil
            refresh(resettingSelection: true)
            return true
        }
        return false
    }

    /// Closes the palette: cancels the pending search, then the host's `onClose`.
    public func close() {
        cancelSearch()
        suggestion?.cancel()
        preparing?.cancel()
        onClose?()
    }

    // MARK: Actions

    public func perform(_ action: PaletteAction, of item: PaletteItem) {
        switch action.effect {
        case .run(let run):
            if let picked = pages.isEmpty ? (item.recordsUse ? item.id : nil) : pushedFrom { onUsed?(picked) }
            run()
            close()
        case .apply(let apply):
            apply()
            _ = back()
        case .pushPage(let make):
            guard let page = make() else {
                if let picked = pages.isEmpty ? item.id : pushedFrom { onUsed?(picked) }
                close()
                return
            }
            if pages.isEmpty { pushedFrom = item.id }
            push(page)
        case .push(let page):
            if pages.isEmpty { pushedFrom = item.id }
            push(page)
        case .enterScope(let id):
            guard let target = allScopes.first(where: { $0.id == id }) else { return }
            onUsed?(item.id)
            enter(target, clearingQuery: true)
        case .setHostScope(let target):
            if case .host(let ref) = target, !context.hosts.contains(where: { $0.ref == ref }) { return }
            onUsed?(item.id)
            context.hostScope = target
            if query.isEmpty { refresh(resettingSelection: true) } else { query = "" }
        }
    }

    // MARK: Chips (touch)

    /// The ⇥ scopes the touch field offers as chips (#1082), in this order, where a plugin has them.
    public static let chipScopeIDs = ["sessions", "files", "transcripts"]

    /// The scope chips to show: none on a pushed page.
    public var chipScopes: [PaletteScope] {
        guard page == nil else { return [] }
        let scopes = allScopes
        return Self.chipScopeIDs.compactMap { id in scopes.first { $0.id == id } }
    }

    /// A chip tapped: enters its scope (the query clears), or leaves it when it is the shown one.
    public func toggleScope(_ id: String) {
        guard let target = chipScopes.first(where: { $0.id == id }) else { return }
        if scope?.id == id {
            scope = nil
            if query.isEmpty { refresh(resettingSelection: true) } else { query = "" }
        } else {
            enter(target, clearingQuery: true)
        }
    }

    /// The host chip's choices: the window's host, the others, All hosts; none with one host or on a pushed page.
    public var hostScopes: [PaletteHostScope] {
        guard page == nil, context.hosts.count > 1 else { return [] }
        let others = context.hosts.map(\.ref).filter { $0 != context.windowHost }
        return [PaletteHostScope.host(context.windowHost)] + others.map(PaletteHostScope.host) + [.all]
    }

    /// A host chip pick: scopes the hosts asked (the query clears); a host not connected is ignored.
    public func setHostScope(_ target: PaletteHostScope) {
        guard hostScopes.contains(target) else { return }
        context.hostScope = target
        if query.isEmpty { refresh(resettingSelection: true) } else { query = "" }
    }

    // MARK: Destination (#1428)

    /// The destination chip's text: shown only in a `cyclesDestination` scope, never on a pushed page.
    public var destinationTitle: String? {
        guard page == nil, scope?.cyclesDestination == true else { return nil }
        return context.destination.title
    }

    /// The destination chip's symbol, beside `destinationTitle` (#1489).
    public var destinationSymbol: String? {
        destinationTitle == nil ? nil : context.destination.symbol
    }

    /// Where the tab opens if chosen now: the ⌘K list's selected action, else the selected row's ↵. Only where the
    /// destination chip shows.
    public var landing: PaletteLanding? {
        guard destinationTitle != nil else { return nil }
        let action: PaletteAction? = if let list = actionList {
            list.actions.indices.contains(list.selected) ? list.actions[list.selected] : nil
        } else {
            selectedRow?.item.actions.first
        }
        return action?.landing?().map { PaletteLanding(region: $0, isPicked: pickedDestination) }
    }

    /// ⇥ or a chip tap in a `cyclesDestination` scope: the next destination (Main → Side → Bottom, never back to Auto), the
    /// selection kept. False elsewhere.
    @discardableResult public func cycleDestination() -> Bool {
        guard page == nil, scope?.cyclesDestination == true else { return false }
        context.destination = context.destination.next
        pickedDestination = true
        refresh(resettingSelection: false)
        return true
    }

    /// Pushes `page` over the shown one (a page's own control, e.g. New Session's project ▾).
    public func pushPage(_ page: PalettePage) { push(page) }

    private func push(_ page: PalettePage) {
        cancelSearch()
        savedQueries.append(query)
        savedForms.append((formValues, formFocus))
        pages.append(page)
        loadForm()
        if query.isEmpty { refresh(resettingSelection: true) } else { query = "" }
    }

    /// The shown form's fields: as `saved` when it was covered, else as they start.
    private func loadForm(_ saved: (values: [String: String], focus: String?)? = nil) {
        formValues = Dictionary(uniqueKeysWithValues: (form?.fields ?? []).map { ($0.id, saved?.values[$0.id] ?? $0.initial) })
        formPlaceholders = [:]
        formFocus = (form == nil ? nil : saved?.focus) ?? form?.fields.first { $0.takesFocus && $0.isShown(for: formValues) }?.id
        suggestForm()
    }

    /// Asks the shown form for placeholders once the values stop changing (the search's debounce); an answer for a page
    /// or values since left is dropped.
    private func suggestForm() {
        suggestion?.cancel()
        suggestion = nil
        guard let suggest = form?.suggest else { return }
        let values = formValues, pageID = page?.id, clock = clock, delay = debounce
        suggestion = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            let answer = await suggest(values)
            guard !Task.isCancelled, let self, self.page?.id == pageID, self.formValues == values else { return }
            self.formPlaceholders = answer
        }
    }

    /// ⇥ / ⇧⇥ in a form: the next / previous field, wrapping. AppKit's key-view loop doesn't reach a panel's fields.
    private func moveFormFocus(by step: Int) -> Bool {
        let ids = visibleFormFields.filter(\.takesFocus).map(\.id)
        guard !ids.isEmpty else { return false }
        let current = formFocus.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
        formFocus = ids[((current + step) % ids.count + ids.count) % ids.count]
        return true
    }

    private func submit(_ form: PaletteForm) -> Bool {
        guard !isSubmitting, form.validate(formInput).canSubmit else { return false }
        isSubmitting = true
        formError = nil
        let values = formInput, pageID = page?.id
        Task { [weak self] in
            let error = await form.submit(values)
            guard let self, self.page?.id == pageID, self.isSubmitting else { return }
            self.isSubmitting = false
            if let error {
                self.formError = error
            } else {
                if let picked = self.pushedFrom { self.onUsed?(picked) }
                self.close()
            }
        }
        return true
    }

    private var allScopes: [PaletteScope] { plugins.flatMap(\.scopes) }

    private func enter(_ target: PaletteScope, clearingQuery: Bool = false) {
        scope = target
        if clearingQuery, !query.isEmpty { query = "" } else { refresh(resettingSelection: true) }
    }

    private func cycleHostScope() -> Bool {
        let cycle = hostScopes
        guard !cycle.isEmpty else { return false }
        let index = cycle.firstIndex(of: context.hostScope) ?? 0
        context.hostScope = cycle[(index + 1) % cycle.count]
        refresh(resettingSelection: true)
        return true
    }

    // MARK: Results

    private func refresh(resettingSelection: Bool) {
        cancelSearch()
        asyncRows = []
        rebuild()
        if resettingSelection || selectedRow == nil { selectedID = rows.first?.id }
        startSearch()
    }

    /// Recomputes `sections` from the instant items and the async rows so far; the selection stays unless it went.
    private func rebuild() {
        if let page {
            guard case .list(let items) = page.content else { sections = []; return }
            let ranked = PaletteMatcher.ranked(items, query: query, usage: usage, keywords: \.keywords, key: \.id, title: \.title)
            let section = PaletteSection(id: page.id, title: "", order: 0)
            sections = ranked.isEmpty ? [] : [PaletteResultSection(section: section, rows: dedup(ranked.map { PaletteRow(item: $0.element, match: $0.match) }))]
            return
        }
        showsDirect = false
        if let direct = directSection {
            showsDirect = true
            sections = direct.rows.isEmpty ? [] : [direct]
            return
        }
        let known = orderedSections
        let isEmptyState = query.isEmpty && scope == nil
        let instant = { (item: PaletteItem) in known.contains { $0.id == item.section && !$0.isAsync } }
        var result: [PaletteResultSection] = []
        var seen = Set<String>()
        if isEmptyState, !recents.isEmpty {
            let offered = Dictionary(plugins.flatMap { $0.recentItems(in: context) }.filter(instant).map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
            let recent = recents.compactMap { offered[$0] }.prefix(Self.maxRecentRows)
            seen = Set(recent.map(\.id))
            if !recent.isEmpty {
                let rows = recent.map { PaletteRow(item: $0, match: .init(tier: .all, offsets: [])) }
                result.append(PaletteResultSection(section: .recent, rows: dedup(rows)))
            }
        }
        let candidates = (isEmptyState ? plugins.flatMap { $0.emptyStateItems(in: context) } : plugins.flatMap { $0.items(in: context) })
            .filter { item in instant(item) && seen.insert(item.id).inserted }
        for section in known {
            let rows: [PaletteRow]
            if section.isAsync {
                rows = asyncRows.filter { $0.item.section == section.id && !seen.contains($0.id) }
            } else if query.isEmpty && scope == nil {
                rows = candidates.filter { $0.section == section.id }.map { PaletteRow(item: $0, match: .init(tier: .all, offsets: [])) }
            } else {
                rows = PaletteMatcher.ranked(
                    candidates.filter { $0.section == section.id }, query: query, usage: usage, keywords: \.keywords, key: \.id,
                    title: \.title
                ).map { PaletteRow(item: $0.element, match: $0.match) }
            }
            if !rows.isEmpty { result.append(PaletteResultSection(section: section, rows: dedup(rows))) }
        }
        sections = result
    }

    /// The rows a plugin's own query syntax asks for (`PalettePlugin.directItems`), at the root only: shown alone.
    private var directSection: PaletteResultSection? {
        guard page == nil, scope == nil, !query.isEmpty else { return nil }
        for plugin in plugins {
            guard let items = plugin.directItems(for: query, in: context) else { continue }
            let id = items.first?.section ?? plugin.id
            let section = plugin.sections.first { $0.id == id } ?? PaletteSection(id: id, title: "", order: 0)
            let rows = dedup(items.map { PaletteRow(item: $0, match: PaletteMatch(tier: .all, offsets: [])) })
            return PaletteResultSection(section: section, rows: rows)
        }
        return nil
    }

    private func dedup(_ rows: [PaletteRow]) -> [PaletteRow] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    /// Every plugin's sections (first declaration of an id wins), in scope only the scope's: instant by order, then async.
    private var orderedSections: [PaletteSection] {
        var seen = Set<String>()
        let all = plugins.flatMap(\.sections).filter { seen.insert($0.id).inserted }
            .filter { scope?.sections.contains($0.id) ?? true }
        return all.enumerated().sorted { lhs, rhs in
            if lhs.element.isAsync != rhs.element.isAsync { return !lhs.element.isAsync }
            if lhs.element.order != rhs.element.order { return lhs.element.order < rhs.element.order }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func cancelSearch() {
        generation += 1
        search?.cancel()
        search = nil
        isSearching = false
    }

    /// Asks every plugin on every target host, after the debounce; merges each answer as it arrives, dropping any that
    /// arrives after the next keystroke.
    private func startSearch() {
        let asked = Set(orderedSections.filter(\.isAsync).map(\.id))
        guard page == nil, !query.isEmpty, !asked.isEmpty, !showsDirect else { return }
        let generation = generation, query = query, context = context.searching(in: scope?.id), clock = clock, debounce = debounce
        let asyncPlugins = plugins.filter { $0.sections.contains { asked.contains($0.id) } }
        let jobs = context.targetHosts.flatMap { host in asyncPlugins.map { PaletteSearchJob(plugin: $0, host: host) } }
        isSearching = true
        search = Task { [weak self] in
            do { try await clock.sleep(for: debounce) } catch { return }
            await withTaskGroup(of: [PaletteItem].self) { group in
                for job in jobs {
                    group.addTask { await job.plugin.asyncItems(matching: query, on: job.host, in: context) }
                }
                for await items in group {
                    guard let self, self.generation == generation else { return }
                    self.merge(items)
                }
            }
            guard let self, self.generation == generation else { return }
            self.isSearching = false
        }
    }

    private func merge(_ items: [PaletteItem]) {
        guard !items.isEmpty else { return }
        let shown = Set(asyncRows.map(\.id))
        asyncRows += items.filter { !shown.contains($0.id) }.map { item in
            PaletteRow(item: item, match: PaletteMatcher.match(query, title: item.title, keywords: item.keywords)
                ?? PaletteMatch(tier: .all, offsets: []))
        }
        rebuild()
        if selectedRow == nil { selectedID = rows.first?.id }
    }

}
