import Foundation
import Observation
import PercolatorProtocol

/// Which panel tab a `PanelTabModel` shows.
public struct PanelTabKey: Hashable, Sendable {
    public let session: SessionID
    public let tab: PanelTabID

    public init(session: SessionID, tab: PanelTabID) {
        self.session = session
        self.tab = tab
    }
}

/// What a `PanelTabModel` asks of its daemon (`DaemonStore`; a fake in tests).
@MainActor
public protocol PanelTabSource: AnyObject {
    /// +1 per adopted link (observed: a new link asks for the view again).
    var linkGeneration: Int { get }
    func supports(method: String) -> Bool
    /// The daemon loads a detail again without running the answer's `then` (`PanelUserInput.reloadDetail`).
    var reloadsPanelDetails: Bool { get }
    func session(_ id: SessionID) -> Session?
    /// The host's projects (a project pick names them).
    var projects: [Project] { get }
    func panelViews() -> AsyncStream<PanelView>
    func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView
    func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws
    func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws
    func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed
    func trustPanel(session: SessionID, panel: String, hash: String) async throws
    func refreshPanel(session: SessionID, tab: PanelTabID) async throws
    func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage
    func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws
}

extension DaemonStore: PanelTabSource {
    public var reloadsPanelDetails: Bool { (peerProtocol ?? 0) >= ProtocolVersion.panelDetailReload }
}

/// What only the clicking device does after a click (#1424): set by the view hosting the tab (PercolatorUI's default
/// copies to the platform pasteboard and selects the session in its scene).
@MainActor
public protocol PanelEffects: AnyObject {
    func copy(_ text: String)
    func show(session: SessionID)
    /// `composer.insert` (#1425): into `insert.agentID`'s composer draft in this window, shown; never sent.
    func insert(_ insert: PanelComposerInsert, in session: SessionID)
    /// `settings.open` (#1568): the tab's settings sheet, in this window.
    func showSettings(of tab: PanelTabKey)
    /// The tab the click opened (#1695): this window takes the person to it.
    func showOpened(_ tab: Surface)
}

/// A `session.create` whose remote matched several of the host's projects, or none: the person picks one (or adds one,
/// #1411); `PanelTabModel.pick(_:project:)` answers it under the same click's key.
public struct PanelProjectPick: Identifiable, Equatable, Sendable {
    public let token: String
    public let remote: String
    public let projects: [ProjectID]
    /// The click's key: the pick's progress shows where the click's did.
    public let key: String?
    public var id: String { token }

    public init(token: String, remote: String, projects: [ProjectID], key: String?) {
        self.token = token
        self.remote = remote
        self.projects = projects
        self.key = key
    }

    /// What the person picks from: the matches in the daemon's order, else (none matched) every project of the host.
    public func choices(in projects: [Project]) -> [Project] {
        guard !self.projects.isEmpty else { return projects }
        return self.projects.compactMap { id in projects.first { $0.id == id } }
    }
}

/// One panel tab as this client shows it (#1419, ADR 0050; spec `docs/internals/panels.md`). The view is the daemon's
/// (a `panel.view` answer on start and on every new link, then `panel.view` events for this tab; an event that arrived
/// after the ask wins over its answer). A run that ends (failed or not) settles flipped checks and answered details.
/// Everything else is this client's alone: row selection (pruned to rows still in the tree), collapsed sections (seeded
/// from the tree's `collapsed`, then the person's), busy actions (a second click while one runs is ignored), flipped
/// checks (shown at once, snapped back when the run fails, the next tree decides after it answers), lazy details
/// (asked once on selection, `failed` with Retry when the act fails or the next tree still lacks it), card moves (shown at
/// once, snapped back when the run fails, `PanelTabModel+Board`) and toolbar edits
/// (shown at once; search debounced by `searchDebounce`; sent as the tab's stored state with the edits on top).
/// Every act here comes from the person's own click (ADR 0050): nothing in a tree calls these by itself. The one exception
/// runs no verb: a detail the tree dropped is loaded again (`reloadDetail`).
@MainActor @Observable
public final class PanelTabModel {
    public enum Phase: Equatable, Sendable {
        case loading
        case live
        /// The daemon refused the first view (tab or session gone): its message.
        case unavailable(String)
    }

    /// A lazy detail being fetched or that failed (its message).
    public enum DetailLoad: Equatable, Sendable {
        case loading
        case failed(String)
    }

    /// A detail as drawn: the program's node, the reason a lazy one didn't load (with Retry), or a spinner.
    public enum ShownDetail: Equatable, Sendable {
        case node(PanelNode)
        case failed(String)
        case loading
    }

    public static let searchDebounce: Duration = .milliseconds(300)
    public static let missingDetailMessage = String(localized: "The panel didn't draw this detail.")

    public let key: PanelTabKey
    public private(set) var view: PanelView? { didSet { syncLoading() } }
    /// The view's `customization`, apart: the tab's menu reads it without waking on every view (#1430).
    public private(set) var customization: PanelCustomization?
    /// The view's `imageHosts`, apart: images don't wake on every view (#1663).
    public private(set) var imageHosts: [String]?
    public private(set) var phase: Phase = .loading { didSet { syncLoading() } }
    public private(set) var selection: Set<String> = []
    /// The last failed act or state change, until dismissed or the next one.
    public internal(set) var actionError: String?
    /// +1 per ⌘F on this tab (`focusSearch()`): the toolbar's search field takes focus on each change.
    public private(set) var searchFocusRequests = 0
    /// The form a button opened in a sheet (`PanelAction.form`), kept current with the tree's copy of it (#1420).
    public internal(set) var sheet: PanelForm?
    /// The field a submit's answer asked to focus (its first error).
    public internal(set) var fieldFocus: PanelFieldFocus?
    /// A project choice the daemon asked for (#1424), until picked or cancelled.
    public internal(set) var projectPick: PanelProjectPick?
    /// Carries out copy and show; nil drops them (a test, a host without a scene). Set by the window that shows the tab
    /// (the last one to appear, become active or click); each click keeps the one set when it was sent.
    @ObservationIgnored public var effects: (any PanelEffects)?

    private var collapsed: [String: Bool] = [:]
    /// Rows with children the person collapsed or expanded (#1436), by row id.
    private var collapsedRows: [String: Bool] = [:]
    private var busy: Set<String> = []
    private var checks: [String: Bool] = [:]
    private var checksInFlight: Set<String> = []
    /// Lazy details being loaded or failed, by row or card id (`PanelTabModel+Details`).
    var details: [String: DetailLoad] = [:]
    /// The selected row's or card's loaded lazy detail, shown while the tree leaves it out.
    var keptDetail: KeptDetail?
    /// The lazy rows and cards whose detail the shown tree brought: missing in the tree before it.
    @ObservationIgnored var detailsGained: Set<String> = []
    /// Card moves shown before the tree has them (`PanelTabModel+Board`), oldest first.
    var pendingMoves: [PendingMove] = []
    @ObservationIgnored var nextMoveID = 0
    /// +1 per new tree or run end `apply` settled on: a move answered after one already came settles at once.
    @ObservationIgnored var viewSettles = 0
    /// Rows and cards whose detail act answered: the next newer tree resolves them.
    @ObservationIgnored var detailsAnswered: [String: Date?] = [:]
    private var edits: [String: JSONValue] = [:]
    /// Changed columns by table id (`PanelTabModel+Table`).
    var columnEdits: [String: ColumnsEdit] = [:]
    @ObservationIgnored var nextColumnsEdit = 0
    /// Form values typed here, by form then field id (`.null`: cleared), until a submit's answer or cancel.
    var formEdits: [PanelFormKey: [String: JSONValue]] = [:]
    /// Forms whose submit is in flight.
    var submitting: Set<PanelFormKey> = []
    /// Forms whose submit answered, with the tree's time when sent: the next newer tree (or the run's end) resolves them.
    @ObservationIgnored var submitsAnswered: [PanelFormKey: Date?] = [:]
    /// The form whose field has keyboard focus (set by the view): list keys leave typing alone.
    @ObservationIgnored public var editingForm: PanelFormKey?

    /// Remote images shown, by address (`PanelTabModel+Images`).
    @ObservationIgnored var images: [URL: PanelImageEntry] = [:]
    @ObservationIgnored var imageUses = 0
    @ObservationIgnored var imageAsks = 0
    /// Image requests not answered yet.
    @ObservationIgnored var imageLoads = 0
    /// Hosts whose Always Load click isn't answered yet.
    var allowingImageHosts: Set<String> = []

    @ObservationIgnored let source: any PanelTabSource
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private let reportLoading: ((Bool) -> Void)?
    @ObservationIgnored private var follow: Task<Void, Never>?
    @ObservationIgnored private var linkWatch: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    private var started = false { didSet { syncLoading() } }
    @ObservationIgnored private var stopped = false { didSet { syncLoading() } }
    @ObservationIgnored private var reportedLoading = false
    /// The last ask for the first view failed (the link dropped): nothing loads until one answers.
    private var unanswered = false { didSet { syncLoading() } }
    /// Views of this tab that arrived by event: an answer asked before the latest one is older than it.
    @ObservationIgnored private var events = 0
    /// The newest `panel.view` asked: only its answer applies.
    @ObservationIgnored private var asks = 0
    /// A running view was seen since the last finished one: the next finished view ends that run (even one that failed
    /// and kept the tree and its `updatedAt`).
    @ObservationIgnored private var runSeen = false
    /// The run the person asked for last, until its end (`OwnRun.ended(by:)`) or its request's refusal.
    private var ownRun: OwnRun? { didSet { syncLoading() } }
    @ObservationIgnored private var ownRunAsks = 0
    /// Test seam: acts sent and not answered yet.
    private(set) var actsInFlight = 0

    /// `reportLoading` is told each change of `isLoading` (`PanelLoadingTabs`), and its end when the model stops.
    public init(
        key: PanelTabKey, source: any PanelTabSource, topic: SessionTopic? = nil, clock: any Clock<Duration> = ContinuousClock(),
        reportLoading: ((Bool) -> Void)? = nil
    ) {
        self.key = key
        self.source = source
        self.clock = clock
        self.reportLoading = reportLoading
        hold = TopicHold(topic)
    }

    isolated deinit {
        follow?.cancel()
        linkWatch?.cancel()
        retryTask?.cancel()
        searchTask?.cancel()
    }

    // MARK: Reads

    /// The tab as the mirror has it (title, symbol, badge, stored toolbar state).
    public var tab: PanelTab? { source.session(key.session)?.panelTabs?.first { $0.id == key.tab } }
    public var tree: PanelTree? { view?.tree }
    var hasActInFlight: Bool { actsInFlight > 0 }

    /// The tab is loading (#1539): its first load (nothing to show yet), or a run the person caused (a toolbar change,
    /// Refresh, Retry); never a background run over a tree, nor a tab that can't run (approval, problem, unavailable).
    public var isLoading: Bool {
        if case .unavailable = phase { return false }
        guard let view else { return started && !unanswered }
        guard view.approval == nil, view.problem == nil else { return false }
        return Self.isFirstLoad(view) || (ownRun != nil && view.running)
    }

    private static func isFirstLoad(_ view: PanelView) -> Bool { view.tree == nil && view.error == nil }

    /// Tells `reportLoading` when `isLoading` changed: after every change of what it reads.
    private func syncLoading() {
        let loading = !stopped && isLoading
        guard loading != reportedLoading else { return }
        reportedLoading = loading
        reportLoading?(loading)
    }

    /// Whether the daemon knows `panel.refresh` (an older one in the window doesn't): Refresh and Retry show only then.
    public var canRefresh: Bool { source.supports(method: "panel.refresh") }

    /// The sections of a list or table.
    public var sections: [PanelSection]? { tree?.body.rowList?.sections }

    public func row(_ id: String) -> PanelRow? {
        sections?.lazy.flatMap(\.allRows).first { $0.id == id }
    }

    public func isCollapsed(_ section: PanelSection) -> Bool {
        guard section.collapsible == true else { return false }
        return collapsed[section.id] ?? (section.collapsed ?? false)
    }

    /// A row with children (#1436): the person's choice, else the tree's `collapsed`. A leaf is never collapsed.
    public func isCollapsed(_ row: PanelRow) -> Bool {
        guard !(row.children ?? []).isEmpty else { return false }
        return collapsedRows[row.id] ?? (row.collapsed ?? false)
    }

    /// A click on `id` is running: sent from here, or any client's as the daemon reports it (`PanelView.acts`).
    public func isBusy(_ id: String) -> Bool { busy.contains(id) || view?.acts?[id] == .running }

    /// Why the last click on `id` failed (any client's), until a newer tree or another click.
    public func actFailure(_ id: String) -> String? {
        guard case .failed(let message)? = view?.acts?[id] else { return nil }
        return message
    }

    /// The row's check as shown: a flip waiting for its answer, else the tree's.
    public func checkValue(_ row: PanelRow) -> Bool? {
        guard let check = row.check else { return nil }
        return checks[row.id] ?? check.value
    }

    public func detailLoad(row: String) -> DetailLoad? { details[row] }

    /// A toolbar control's value as shown: this client's edit, else the tab's stored state, else the tree's.
    public func value(of id: String) -> JSONValue? {
        if let edit = edits[id] { return edit }
        if let stored = tab?.state?[id] { return stored }
        return tree?.toolbarItems.lazy.compactMap { Self.treeValue(of: $0, id: id) }.first
    }

    /// A picker's value as shown: a stored one it no longer offers gives way to the tree's, else to its default.
    public func shownValue(of choice: PanelChoice) -> String {
        let value = value(of: choice.id)?.stringValue ?? ""
        return choice.options.contains { $0.value == value } ? value : choice.value ?? choice.default ?? value
    }

    /// The person picked `value`: stored unless it already is, also when it is what the tree shows on its own.
    public func pick(_ value: String, for choice: PanelChoice) {
        guard (edits[choice.id] ?? tab?.state?[choice.id]) != .string(value) else { return }
        setValue(.string(value), for: choice.id, debounced: false)
    }

    /// How many of a menu's controls are away from the default they state (#1656).
    public func activeFilters(in menu: PanelToolbarMenu) -> Int { menu.items.count { clearedValue(of: $0) != nil } }

    /// Sets a menu's active controls back to their defaults, in one change.
    public func clearFilters(in menu: PanelToolbarMenu) {
        setValues(Dictionary(menu.items.compactMap(clearedValue), uniquingKeysWith: { first, _ in first }))
    }

    /// The default an active control goes back to; nil when it states none or shows it.
    private func clearedValue(of item: PanelToolbarItem) -> (String, JSONValue)? {
        switch item {
        case .picker(let choice):
            guard let cleared = choice.default, shownValue(of: choice) != cleared else { return nil }
            return (choice.id, .string(cleared))
        case .toggle(let toggle):
            guard let cleared = toggle.default, (value(of: toggle.id)?.boolValue ?? toggle.value) != cleared else { return nil }
            return (toggle.id, .bool(cleared))
        case .segmented, .search, .button, .spacer, .menu, .unknown: return nil
        }
    }

    // MARK: Lifecycle

    /// Follows the tab's views, after `previous` (a predecessor's teardown) is done. The view is asked again on every new
    /// link (the daemon keeps views in memory and runs a tab on its next `panel.view`), and after a passing failure with
    /// `Backoff.standard`; `notFound`/`invalidRequest` make the tab unavailable.
    public func start(after previous: Task<Void, Never>? = nil) {
        guard !started, !stopped else { return }
        started = true
        let views = source.panelViews()
        let source = source
        let links = Observations { @MainActor in source.linkGeneration }
        // The generation at start is the baseline, read here (a bump before the watcher's first turn must count).
        var seen = source.linkGeneration
        follow = Task { [weak self] in
            await previous?.value
            await self?.hold.join()
            self?.ask()
            for await view in views {
                guard let self, !self.stopped else { return }
                guard view.tabID == self.key.tab else { continue }
                self.events += 1
                self.apply(view)
            }
        }
        linkWatch = Task { [weak self] in
            for await generation in links {
                guard let self, !self.stopped else { return }
                guard generation != seen else { continue }
                seen = generation
                self.ask()
                self.retryWaitingImages()
            }
        }
    }

    public func stop() async {
        guard !stopped else { return }
        stopped = true
        follow?.cancel()
        linkWatch?.cancel()
        retryTask?.cancel()
        searchTask?.cancel()
        await hold.leave()
    }

    /// Asks for the view; `failures` = passing failures in a row before this ask.
    private func ask(failures: Int = 0) {
        retryTask?.cancel()
        asks += 1
        let ask = asks
        let eventsBefore = events
        Task { [weak self, source, key] in
            do {
                let view = try await source.panelView(session: key.session, tab: key.tab)
                guard let self, !self.stopped, ask == self.asks else { return }
                if self.events == eventsBefore { self.apply(view) }
                self.phase = .live
            } catch {
                guard let self, !self.stopped, ask == self.asks else { return }
                switch (error as? ProtocolError)?.code {
                case .notFound?, .invalidRequest?:
                    if self.events == eventsBefore { self.phase = .unavailable(Self.message(error)) }
                default:
                    self.retry(after: failures + 1)
                }
            }
        }
    }

    private func retry(after failures: Int) {
        unanswered = true
        retryTask = Task { [weak self, clock] in
            do { try await clock.sleep(for: Backoff.standard.delay(forAttempt: failures)) } catch { return }
            guard let self, !self.stopped else { return }
            self.ask(failures: failures)
        }
    }

    private func apply(_ view: PanelView) {
        let previous = self.view?.updatedAt
        if view.updatedAt != previous { detailsGained = Self.detailsGained(by: view.tree, since: tree) }
        self.view = view
        if customization != view.customization { customization = view.customization }
        if imageHosts != view.imageHosts {
            imageHosts = view.imageHosts
            imageHostsChanged()
        }
        if unanswered { unanswered = false }
        if phase != .live { phase = .live }
        let runEnded = runSeen && !view.running
        runSeen = view.running
        followOwnRun(view)
        guard view.updatedAt != previous || runEnded else { return }
        viewSettles += 1
        retryWaitingImages()
        selection = liftingHiddenSelection(selection.intersection(selectableIDs))
        for id in checks.keys where !checksInFlight.contains(id) { checks[id] = nil }
        settleMoves()
        settleDetails(runEnded: runEnded)
        settleForms(runEnded: runEnded)
    }

    // MARK: Person's actions

    public func dismissActionError() { actionError = nil }

    /// Whether the tree's toolbar has a search field (⌘F is live on this tab only then).
    public var hasSearch: Bool {
        tree?.toolbar?.contains { if case .search = $0 { true } else { false } } ?? false
    }

    /// ⌘F: asks the toolbar's search field to take focus.
    public func focusSearch() {
        guard hasSearch else { return }
        searchFocusRequests += 1
    }

    public func toggleCollapsed(_ section: PanelSection) {
        collapsed[section.id] = !isCollapsed(section)
    }

    public func toggleCollapsed(_ row: PanelRow) { setCollapsed(row, !isCollapsed(row)) }

    /// Collapses or expands a row with children (a leaf stays as it is). Collapsing hides its descendants: a selected
    /// one is replaced by the row itself (dropped if it's disabled), so the detail never shows a hidden row.
    public func setCollapsed(_ row: PanelRow, _ value: Bool) {
        guard !(row.children ?? []).isEmpty, isCollapsed(row) != value else { return }
        collapsedRows[row.id] = value
        guard value else { return }
        let hidden = Set(row.withDescendants.dropFirst().map(\.id))
        guard !selection.isDisjoint(with: hidden) else { return }
        select(selection.subtracting(hidden).union(row.disabled == true ? [] : [row.id]))
    }

    /// The selection with each row hidden under a collapsed row swapped for its nearest drawn ancestor (dropped when
    /// that one is disabled): what a redraw leaves, as collapsing by hand does.
    private func liftingHiddenSelection(_ selection: Set<String>) -> Set<String> {
        var lifted: Set<String> = []
        func visit(_ rows: [PanelRow], shutAncestor: PanelRow?) {
            for row in rows {
                if selection.contains(row.id) {
                    if let shutAncestor {
                        if shutAncestor.disabled != true { lifted.insert(shutAncestor.id) }
                    } else {
                        lifted.insert(row.id)
                    }
                }
                visit(row.children ?? [], shutAncestor: shutAncestor ?? (isCollapsed(row) ? row : nil))
            }
        }
        for section in sections ?? [] { visit(section.rows, shutAncestor: nil) }
        return lifted.union(selection.subtracting(Set((sections ?? []).flatMap { $0.allRows.map(\.id) })))
    }

    /// Selects `rows`; one lazy row or card without its detail asks the program for it (once until Retry).
    public func select(_ rows: Set<String>) {
        selection = rows
        askForSelectedDetail()
    }

    /// A tree newer than the one shown at `sentAt` is here and no run is going.
    func treeArrived(since sentAt: Date?) -> Bool {
        guard let view, !view.running else { return false }
        return view.updatedAt != sentAt
    }

    /// Runs `action` (a click on it; `id` is its a11y id and busy key) for `rows`; ignored while it runs or disabled.
    /// A button with a `form` opens it in a sheet instead (fresh values, nothing runs).
    public func run(_ action: PanelAction, id: String, rows: [String]?) {
        guard action.disabled != true, !isBusy(id) else { return }
        if let form = action.form { return openSheet(form) }
        guard let verb = action.action else { return }
        busy.insert(id)
        send(.action(verb, rows: rows), key: id) { [weak self] error in
            self?.busy.remove(id)
            if let error { self?.actionError = Self.message(error) }
        }
    }

    /// A click on a link in a detail's Markdown (#1659): the daemon opens a web one as `open.url`; any other does nothing.
    public func openLink(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        send(.link(url: url.absoluteString)) { [weak self] error in
            if let error { self?.actionError = Self.message(error) }
        }
    }

    public func flipCheck(_ row: PanelRow) {
        guard let check = row.check, row.disabled != true, !checksInFlight.contains(row.id) else { return }
        let value = !(checks[row.id] ?? check.value)
        checks[row.id] = value
        checksInFlight.insert(row.id)
        let sentAt = view?.updatedAt
        send(.check(row: row.id, value: value, action: check.action), key: Self.checkKey(row.id)) { [weak self] error in
            guard let self else { return }
            self.checksInFlight.remove(row.id)
            if let error {
                self.checks[row.id] = nil
                self.actionError = Self.message(error)
            } else if self.treeArrived(since: sentAt) {
                // The tree the flip's run printed came before this answer: it decides.
                self.checks[row.id] = nil
            }
        }
    }

    /// A toolbar control changed. `debounced` (search) waits `searchDebounce` after the last change.
    public func setValue(_ value: JSONValue, for id: String, debounced: Bool) {
        edits[id] = value
        searchTask?.cancel()
        guard debounced else { return sendState() }
        searchTask = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.searchDebounce) } catch { return }
            self?.sendState()
        }
    }

    private func setValues(_ values: [String: JSONValue]) {
        guard !values.isEmpty else { return }
        edits.merge(values) { $1 }
        searchTask?.cancel()
        sendState()
    }

    private func sendState() {
        let sent = edits
        let state = (tab?.state ?? [:]).merging(sent) { _, edit in edit }
        let ask = askOwnRun()
        Task { [weak self, source, key] in
            do {
                try await source.setPanelState(session: key.session, tab: key.tab, state: state)
                self?.dropEdits(sent)
            } catch {
                self?.dropEdits(sent)
                self?.ownRunRefused(ask)
                self?.actionError = Self.message(error)
            }
        }
    }

    /// A run the person caused: the daemon answers at once and runs after, so the view as it is now is the baseline.
    private func askOwnRun() -> Int {
        ownRunAsks += 1
        ownRun = OwnRun(ask: ownRunAsks, updatedAt: view?.updatedAt, error: view?.error)
        return ownRunAsks
    }

    private func ownRunRefused(_ ask: Int) {
        if ownRun?.ask == ask { ownRun = nil }
    }

    private func followOwnRun(_ view: PanelView) {
        guard let run = ownRun else { return }
        if view.running {
            if !run.seenRunning { ownRun?.seenRunning = true }
        } else if run.ended(by: view) {
            ownRun = nil
        }
    }

    /// Edits sent are dropped once answered (the stored state shows them) unless a newer edit replaced them.
    private func dropEdits(_ sent: [String: JSONValue]) {
        for (id, value) in sent where edits[id] == value { edits[id] = nil }
    }

    public func refresh() {
        let ask = askOwnRun()
        Task { [weak self] in
            do { try await self?.sendRefresh(ask) } catch { self?.actionError = Self.message(error) }
        }
    }

    /// Refresh from outside the tab (its menu, #1539): throws the refusal instead of showing it in the panel.
    /// A tab with no view yet asks for it first: the run's end is told from it, and asking runs a tab that never ran (its
    /// answer, empty, may come before that run starts): no refresh on top, which would kill and restart it.
    func refreshThrowing() async throws {
        if view == nil {
            let eventsBefore = events
            let first = try await source.panelView(session: key.session, tab: key.tab)
            if view == nil, events == eventsBefore, !stopped { apply(first) }
            if Self.isFirstLoad(first), first.approval == nil, first.problem == nil { return }
        }
        try await sendRefresh(askOwnRun())
    }

    /// Returns once no run of the person's (nor the first load) goes any more, the tab (`hadTab`: the mirror had it when the
    /// run was asked) is gone, or the task is cancelled.
    func ownRunEnds(hadTab: Bool) async {
        let ended = Observations { @MainActor [weak self] in
            guard let self else { return true }
            return (ownRun == nil && !isLoading) || (hadTab && tab == nil)
        }
        for await ended in ended where ended { return }
    }

    private func sendRefresh(_ ask: Int) async throws {
        do {
            try await source.refreshPanel(session: key.session, tab: key.tab)
        } catch {
            ownRunRefused(ask)
            throw error
        }
    }

    /// Approves the project panel at the hash its view showed ("Approve to run").
    public func approve() {
        guard let approval = view?.approval else { return }
        Task { [weak self, source, key] in
            do {
                try await source.trustPanel(session: key.session, panel: approval.panel, hash: approval.hash)
            } catch {
                self?.actionError = Self.message(error)
            }
        }
    }

    /// Answers the shown project pick with the person's choice (the session is created under the same click). Takes the
    /// pick the dialog presented: its dismissal may clear `projectPick` before the button's action runs.
    public func pick(_ pick: PanelProjectPick, project: ProjectID) {
        if projectPick?.token == pick.token { projectPick = nil }
        send(.pick(token: pick.token, project: project), key: pick.key) { [weak self] error in
            if let error { self?.actionError = Self.message(error) }
        }
    }

    public func cancelPick() { projectPick = nil }

    /// The projects `pick` offers (`PanelProjectPick.choices`).
    public func choices(for pick: PanelProjectPick) -> [Project] { pick.choices(in: source.projects) }

    /// Sends the click; once answered, carries out what only this client can do (`effect`), then `done`, then goes to the tab
    /// the click opened.
    func send(_ input: PanelUserInput, key clickKey: String? = nil, then done: @escaping @MainActor ((any Error)?) -> Void) {
        actsInFlight += 1
        // The window that clicked: one claiming the tab meanwhile doesn't take this click's effect.
        let effects = effects
        Task { [weak self, source, key] in
            var failure: (any Error)?
            var acted: PanelActed?
            do { acted = try await source.actInPanel(session: key.session, tab: key.tab, input: input, key: clickKey) } catch { failure = error }
            guard let self else { return done(failure) }
            self.actsInFlight -= 1
            if let effect = acted?.effect, !self.stopped { self.perform(effect, key: clickKey, effects: effects) }
            done(failure)
            if let tab = acted?.openedTab, !self.stopped { self.showOpened(tab, by: input, effects: effects) }
            // A click in a kept detail the tree no longer carries: load it again, so the next one runs.
            if (failure as? ProtocolError)?.code == .panelActionGone, !self.stopped { self.reloadSelectedDetail() }
        }
    }

    /// #1695: goes to the tab, unless a form holds the person here (the tab stays revealed). A form's sheet closes: it would cover
    /// the tab, and maybe no newer tree comes to close it.
    private func showOpened(_ tab: Surface, by input: PanelUserInput, effects: (any PanelEffects)?) {
        let submitted: PanelFormKey? = if case .submit(let form, let verb, _) = input { PanelFormKey(id: form, submit: verb) } else { nil }
        guard !formHoldsPerson(submitted: submitted) else { return }
        sheet = nil
        effects?.showOpened(tab)
    }

    private func perform(_ effect: PanelClientEffect, key: String?, effects: (any PanelEffects)?) {
        switch effect {
        case .copy(let text): effects?.copy(text)
        case .show(let session): effects?.show(session: session)
        case .insert(let insert): effects?.insert(insert, in: self.key.session)
        case .settings: effects?.showSettings(of: self.key)
        case .pickProject(let token, let remote, let projects):
            projectPick = PanelProjectPick(token: token, remote: remote, projects: projects, key: key)
        }
    }

    /// The keys a check, a card move and a form's submit show their progress under (their accessibility ids).
    public nonisolated static func checkKey(_ row: String) -> String { "panel-check-\(row)" }
    public nonisolated static func cardKey(_ card: String) -> String { "panel-card-\(card)" }
    public nonisolated static func formKey(_ form: String) -> String { "panel-form-\(form)" }

    // MARK: Helpers

    static func message(_ error: any Error) -> String {
        (error as? ProtocolError)?.message ?? error.localizedDescription
    }

    private static func treeValue(of item: PanelToolbarItem, id: String) -> JSONValue? {
        switch item {
        case .segmented(let choice) where choice.id == id, .picker(let choice) where choice.id == id: choice.value.map(JSONValue.string)
        case .search(let search) where search.id == id: .string(search.value ?? "")
        case .toggle(let toggle) where toggle.id == id: .bool(toggle.value)
        default: nil
        }
    }
}

/// A run the person asked for (#1487) and the view shown when they did.
struct OwnRun: Equatable {
    let ask: Int
    let updatedAt: Date?
    let error: PanelRunError?
    var seenRunning = false

    /// A finished view ends it once it was seen running, or (its running view coalesced away) by a new tree or failure.
    func ended(by view: PanelView) -> Bool {
        !view.running && (seenRunning || view.updatedAt != updatedAt || view.error != error)
    }
}
