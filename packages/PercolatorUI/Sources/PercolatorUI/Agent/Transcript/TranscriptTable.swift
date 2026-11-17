#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI

/// The transcript's macOS container: an `NSScrollView` around a single-column, view-based `NSTableView` whose rows are
/// the SwiftUI row views. Each row's height is measured once at the column width (when it is about to show) and cached,
/// or estimated from its content (`RowHeightEstimator`) until then, so an open costs the visible rows only and the
/// scroller's size never depends on a neighbour's height. `TranscriptScroller` keeps the bottom (pinned) or the first
/// visible row in place through every change. A cell whose content changes size by itself (streaming, async
/// highlighting, an expansion) reports its new natural height through `onGeometryChange` and is re-measured on the next
/// run-loop turn.
struct TranscriptTable: NSViewRepresentable {
    let rows: TranscriptRows
    let isTurnActive: Bool
    let retry: (() -> Void)?
    let showsLoadEarlier: Bool
    let isLoadingOlder: Bool
    let loadOlder: (@MainActor @Sendable () async -> Bool)?
    let followRequest: Int
    /// Changes when the Jump to latest pill is pressed: follow again, scrolling there with an animation.
    let jumpRequest: Int
    /// Mirrors "not pinned" for the pill; written on the next run-loop turn, never during an update.
    @Binding var showsJumpToLatest: Bool

    func makeCoordinator() -> TranscriptTableCoordinator { TranscriptTableCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView(switchProbe: context.environment.sessionSwitchProbe)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        context.environment.composerTypeAheadLink?.transcript = scrollView
        coordinator.showsJumpToLatest = $showsJumpToLatest
        coordinator.environmentReducesMotion = context.environment.accessibilityReduceMotion
        coordinator.update(TranscriptTableCoordinator.Input(
            rows: rows, isTurnActive: isTurnActive, retry: retry, showsLoadEarlier: showsLoadEarlier,
            isLoadingOlder: isLoadingOlder, loadOlder: loadOlder, followRequest: followRequest, jumpRequest: jumpRequest,
            openTask: context.environment.openTask, taskKeys: context.environment.taskKeysByToolUse,
            messageActionContext: context.environment.messageActionContext, providerInfo: context.environment.providerInfo,
            linkPreviewer: context.environment.linkPreviewer,
            transcriptAttachments: context.environment.transcriptAttachments,
            transcriptFiles: context.environment.transcriptFiles,
            transcriptLayouts: context.environment.transcriptLayouts
        ))
    }

    /// Takes whatever it is offered. Without this SwiftUI asks AppKit for the scroll view's fitting size, which builds a
    /// constraint engine over every cell's subtree, on each of its transactions. An unspecified dimension (an ideal-size
    /// query, e.g. inside a `fixedSize` or a scroll view) gets a modest stand-in, not the transcript's full height: the
    /// transcript is meant to fill a frame its container gives it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: Self.idealSize)
    }

    static let idealSize = CGSize(width: 480, height: 320)

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: TranscriptTableCoordinator) { coordinator.dismantle() }
}

/// The table's data source and delegate. Table row 0 is a fixed spacer (the transcript's top inset); item `i` is table
/// row `i + 1`, and the last item is the `bottom` spacer.
@MainActor
final class TranscriptTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Input {
        var rows: TranscriptRows
        var isTurnActive: Bool
        var retry: (() -> Void)?
        var showsLoadEarlier: Bool
        var isLoadingOlder: Bool
        var loadOlder: (@MainActor @Sendable () async -> Bool)?
        var followRequest: Int
        var jumpRequest: Int
        var openTask: ((String) -> Void)?
        var taskKeys: [String: String]
        var messageActionContext: MessageActionContext
        var providerInfo: ProviderInfo?
        var linkPreviewer: LinkPreviewer?
        var transcriptAttachments: TranscriptAttachments?
        var transcriptFiles: TranscriptFiles?
        var transcriptLayouts: TranscriptLayoutSource?
    }

    /// The top spacer's height and the bottom item's: with a message row's own `TranscriptRowInsets.standard` above and
    /// below, the content starts and ends `Spacing.xl` from the edges (a tool line or thought at an edge, 3 pt closer).
    static let edgeInset = Double(Spacing.xl - Spacing.l / 2)
    /// Rows this far above and below the viewport are measured before they scroll in, so they never show at an
    /// estimated height.
    static let prefetchMargin = 240.0

    var showsJumpToLatest: Binding<Bool>?
    /// Reduce Motion as the environment says.
    var environmentReducesMotion = false
    var reduceMotion: Bool { reduceMotionOverride ?? environmentReducesMotion }

    private var store = TranscriptItemStore()
    var items: [TranscriptItem] { store.items }
    var versions: [Int] { store.versions }
    var indexByID: [String: Int] { store.indexByID }
    private var rows = TranscriptRows()
    /// The generation of the rows applied last and whether Load earlier led them: the next rows' change hint applies
    /// only on top of exactly those (#628).
    private var appliedGeneration = 0, appliedLeading = 0
    private(set) var retry: (() -> Void)?
    private var loadOlder: (@MainActor @Sendable () async -> Bool)?
    private(set) var openTask: ((String) -> Void)?
    private(set) var taskKeys: [String: String] = [:]
    private(set) var messageActionContext = MessageActionContext()
    private(set) var providerInfo: ProviderInfo?
    private(set) var linkPreviewer: LinkPreviewer?
    private(set) var transcriptAttachments: TranscriptAttachments?, transcriptFiles: TranscriptFiles?
    /// Drawn rows' chrome (#739, `TranscriptTable+Chrome.swift`); their text selection (#740), outliving the cells.
    var chrome = ChromeState()
    private(set) lazy var textSelection = makeTextSelection()
    private var isLoadingOlder = false
    var linksFiles: Bool { transcriptFiles != nil }

    /// The agent's layouts (ADR 0014); nil: `ownLayoutStore`.
    private(set) var layoutSource: TranscriptLayoutSource?
    /// Used without a source: `init`'s (tests: one laying out nothing keeps rows hosted), else its own.
    private(set) lazy var ownLayoutStore = givenLayoutStore ?? TranscriptLayoutStore()
    private let givenLayoutStore: TranscriptLayoutStore?
    /// What rows showed and asked for (`TranscriptTable+Layouts.swift`).
    var layouts = LayoutState()

    private(set) var cache = RowHeightCache()
    private var estimates = RowHeightCache()
    private(set) var scroller = TranscriptScroller()
    let rowState = TranscriptRowState()
    /// Cells made to measure rows that haven't shown yet, by row id; the table takes them when the rows show.
    var prepared: [String: TranscriptCell] = [:]
    static let maxPreparedCells = 32

    private(set) weak var tableView: TranscriptTableView?
    private(set) weak var scrollView: NSScrollView?
    /// A vertical wheel over a code block scrolls the transcript (#550).
    let wheelRouter = TranscriptWheelRouter()

    private var hasUpdated = false
    private var lastFollowRequest = 0
    private var lastJumpRequest = 0
    private var lastTurnActive = false
    private var lastPromptID: String?
    /// Set by Load earlier: the row that was first keeps the top once older rows land above it.
    private var loadEarlierAnchor: TranscriptScroller.Anchor?
    /// The load returned true: the next update is the last that may use `loadEarlierAnchor`.
    private var loadEarlierFinished = false
    /// Our own scrolling and height changes: bounds changes they cause are not the person's.
    private var isAdjusting = false
    private(set) var isAnimatingScroll = false
    private var scrollAnimation: Timer?
    private var publishedPinned = true
    private var lastWidth = 0.0
    private var lastViewportHeight = 0.0
    /// Opening (or a full replace) while pinned waits for a width to measure the bottom rows at.
    private var needsBottomFill = true
    private var pendingHeightChanges = Set<String>()
    /// Rows whose expansion changed, and when: the height pass that moves their height animates it.
    private var expansions: [String: Date] = [:]
    private var heightPassScheduled = false
    private var widthPassScheduled = false
    /// A live resize noted only the rows around the viewport.
    private var needsFullHeightNote = false
    /// Measurements that came back unusable, by id; tried again when the row's cell is made again.
    private var unmeasurable = Set<String>()
    /// Finished replies not parsed yet: never measured, their reports ignored, re-measured when the parse lands (#629).
    let markdown: TranscriptMarkdownWaits
    /// The measuring budget of the person's scroll ticks and the idle pass after them (#629).
    let pacing: TranscriptMeasurePacing
    /// Idle measuring reaches this many viewports (at least the prefetch margin each) above and below the viewport.
    static let idleReach = 3.0

    /// Ends the session switch this transcript was made for once it has drawn rows (#626).
    private var switchWatch: SessionSwitchWatch

    init(switchProbe: SessionSwitchProbe = .shared, parses: MarkdownParses = .shared,
         clock: any Clock<Duration> = ContinuousClock(), layoutStore: TranscriptLayoutStore? = nil) {
        givenLayoutStore = layoutStore
        switchWatch = SessionSwitchWatch(probe: switchProbe)
        markdown = TranscriptMarkdownWaits(parses: parses)
        pacing = TranscriptMeasurePacing(clock: clock)
        super.init()
        rowState.onChange = { [weak self] id in self?.rowStateChanged(id) }
    }

    // MARK: Setup

    /// `switchProbe` (the environment's, set only by tests) replaces the one given at init, before anything was watched.
    func makeScrollView(switchProbe: SessionSwitchProbe? = nil) -> NSScrollView {
        if let switchProbe, switchProbe !== switchWatch.probe { switchWatch = SessionSwitchWatch(probe: switchProbe) }
        switchWatch.mark(.transcriptMake)
        let tableView = TranscriptTableView()
        tableView.coordinator = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("transcript"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.selectionHighlightStyle = .none
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsColumnResizing = false
        tableView.allowsColumnReordering = false
        tableView.allowsEmptySelection = true
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.backgroundColor = .clear
        tableView.focusRingType = .none
        tableView.dataSource = self
        tableView.delegate = self

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        // Also given by `TranscriptView`'s modifier on the representable; set here too so the scroll view carries it
        // whether or not SwiftUI has built its accessibility tree (it does so only for an accessibility client).
        scrollView.setAccessibilityIdentifier("transcript")
        self.tableView = tableView
        self.scrollView = scrollView

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsDidChange), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        center.addObserver(self, selector: #selector(frameDidChange), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        center.addObserver(self, selector: #selector(willStartLiveScroll), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        center.addObserver(self, selector: #selector(didEndLiveScroll), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        wheelRouter.scrollView = scrollView
        wheelRouter.start()
        return scrollView
    }

    func dismantle() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification,
            NSScrollView.willStartLiveScrollNotification, NSScrollView.didEndLiveScrollNotification,
        ]
        for name in names { center.removeObserver(self, name: name, object: nil) }
        endScrollAnimation()
        pacing.cancel()
        wheelRouter.stop()
        rowState.onChange = nil
        chrome.pointerInWindow = nil
        linkPreviewer?.hover.hover(nil, by: self)
    }

    // MARK: Updates

    func update(_ input: Input) {
        let signpost = Perf.transcript.beginInterval(Perf.Name.transcriptUpdate, id: Perf.transcript.makeSignpostID())
        defer { Perf.transcript.endInterval(Perf.Name.transcriptUpdate, signpost) }
        counters.updates += 1
        if !input.rows.isEmpty { switchWatch.mark(.transcriptFill) }
        let promptID = input.rows.last { if case .prompt = $0 { true } else { false } }?.id
        var follow = false
        var jump = false
        if hasUpdated {
            follow = input.followRequest != lastFollowRequest || (input.isTurnActive && !lastTurnActive)
                || (promptID != nil && promptID != lastPromptID)
            jump = input.jumpRequest != lastJumpRequest
        }
        hasUpdated = true
        lastFollowRequest = input.followRequest
        lastJumpRequest = input.jumpRequest
        lastTurnActive = input.isTurnActive
        lastPromptID = promptID
        if follow || jump {
            scroller.follow()
            loadEarlierAnchor = nil
        }

        let contextChanged = input.isLoadingOlder != isLoadingOlder || (input.retry == nil) != (retry == nil)
            || (input.openTask == nil) != (openTask == nil) || input.taskKeys != taskKeys
            || input.providerInfo != providerInfo
            || input.messageActionContext.reader !== messageActionContext.reader
            || input.linkPreviewer !== linkPreviewer || input.transcriptAttachments !== transcriptAttachments
            || input.transcriptFiles !== transcriptFiles
            || input.messageActionContext.queue?.revision != messageActionContext.queue?.revision
            || input.messageActionContext.fork?.revision != messageActionContext.fork?.revision
        retry = input.retry
        loadOlder = input.loadOlder
        openTask = input.openTask
        taskKeys = input.taskKeys
        providerInfo = input.providerInfo
        if input.linkPreviewer !== linkPreviewer { linkPreviewer?.hover.hover(nil, by: self) }  // its bubble: not ours now
        linkPreviewer = input.linkPreviewer
        transcriptAttachments = input.transcriptAttachments
        transcriptFiles = input.transcriptFiles
        markdown.linkingFiles = input.transcriptFiles != nil
        messageActionContext = input.messageActionContext
        isLoadingOlder = input.isLoadingOlder
        layoutSource = input.transcriptLayouts
        rows = input.rows

        let leading = input.showsLoadEarlier && input.loadOlder != nil ? 1 : 0
        let diff = applyRows(input.rows, leading: leading)
        if loadEarlierFinished {
            // The page has landed (this update or the one that prepended it): the anchor waits for nothing else.
            loadEarlierFinished = false
            loadEarlierAnchor = nil
        }
        if contextChanged { refreshCells() }
        requestLayoutsIfStale()
        if jump { jumpToLatest() } else if follow && diff.isEmpty { scrollToBottom(animated: false) }
        publishPin()
        scheduleChromeRefresh()
        if switchWatch.firstRows(!rows.isEmpty) { switchWatch.endAfterCommit() }
    }

    /// Brings the items in line with `rows`: nothing for the rows applied last, their hint's rows when they follow them (#628), else every item compared.
    private func applyRows(_ rows: TranscriptRows, leading: Int) -> TranscriptItemDiff {
        defer { (appliedGeneration, appliedLeading) = (tableView == nil ? 0 : rows.generation, leading) }
        let follows = rows.generation != 0 && leading == appliedLeading && tableView != nil
        if follows, rows.generation == appliedGeneration { return TranscriptItemDiff() }
        if follows, rows.changes?.previous == appliedGeneration,
           let patch = TranscriptItemDiff.following(items, rows: rows, leading: leading, indexOf: { indexByID[$0] }) {
            counters.itemsCompared += patch.compared
            if !patch.diff.isEmpty { commit(patch.diff) { store.apply(patch) } }
            return patch.diff
        }
        let newItems = TranscriptItem.items(rows: rows, showsLoadEarlier: leading == 1)
        let diff = TranscriptItemDiff.between(items, newItems)
        counters.itemsCompared += newItems.count
        if !diff.isEmpty { commit(diff) { store.replace(with: newItems) } }
        return diff
    }

    /// Makes the change to the items (`change`) and updates the table, keeping the reading position.
    private func commit(_ diff: TranscriptItemDiff, change: () -> TranscriptItemStore.Previous) {
        guard let tableView else { return }
        let current = currentAnchor()
        isAdjusting = true
        let previous = change()
        let anchor = loadEarlierAnchorIfPrepending(diff) ?? current
        // Before any cell is hosted: rows that scroll into view later find their blocks parsed (#556).
        MarkdownPrewarm.schedule(MarkdownPrewarm.texts(items, diff), linkingFiles: transcriptFiles != nil, parses: markdown.parses)
        if diff.isFullReplace || !diff.removed.isEmpty {
            let ids = Set(indexByID.keys)
            cache.prune(keeping: ids)
            estimates.prune(keeping: ids)
            unmeasurable.formIntersection(ids)
            markdown.prune(keeping: ids)
            prepared = prepared.filter { indexByID[$0.key] != nil }
            pruneLayouts(keeping: ids)
            rowState.prune(keeping: TranscriptRowState.ids(in: rows))
        }
        // Before the table asks for heights: rows the store has laid out show drawn at once (a warm agent: every row).
        requestLayouts(diff.isFullReplace ? nil : diff.inserted.union(diff.reloaded))
        withoutAnimation {
            if diff.isFullReplace {
                tableView.reloadData()
            } else {
                tableView.beginUpdates()
                if !diff.removed.isEmpty { tableView.removeRows(at: Self.tableRows(diff.removed), withAnimation: []) }
                if !diff.inserted.isEmpty { tableView.insertRows(at: Self.tableRows(diff.inserted), withAnimation: []) }
                tableView.endUpdates()
                if !diff.reloaded.isEmpty {
                    // In place, so a streaming row keeps its SwiftUI state (the reader, the scroll inside a tool).
                    // A shown row keeps its last height until its cell reports the new one (each streamed chunk
                    // would otherwise flash its estimate for a frame).
                    for index in diff.reloaded {
                        guard let cell = cell(forItem: index), isHosted(index) else { continue }
                        let id = items[index].id
                        if let old = previous.version(id), let height = cache.height(forID: id, version: old, width: width) {
                            cache.store(height, forID: id, version: versions[index], width: width)
                        }
                        cell.rootView = content(for: index)
                    }
                    // Drawn rows keep their last layout until the new one lands; a row whose kind changed gets its cell.
                    refreshDrawnCells(Self.tableRows(diff.reloaded))
                    tableView.noteHeightOfRows(withIndexesChanged: Self.tableRows(diff.reloaded))
                }
            }
        }
        if diff.isFullReplace { needsBottomFill = true }
        fitDocument()
        restore(anchor, eligible: previous.existed)
        isAdjusting = false
        if diff.isFullReplace || !diff.inserted.isEmpty { parseShownNow(diff.isFullReplace ? nil : diff.inserted) }
        if needsBottomFill && scroller.pin.isPinned { fillFromBottom() }
        measureNearViewport()
        observeGeometry()
    }

    /// Load earlier's anchor, once rows land above its row (an append while the page loads must not use it up).
    private func loadEarlierAnchorIfPrepending(_ diff: TranscriptItemDiff) -> TranscriptScroller.Anchor? {
        guard let anchor = loadEarlierAnchor, let row = indexByID[anchor.id], let first = diff.inserted.first, first < row else { return nil }
        loadEarlierAnchor = nil
        return anchor
    }

    private static func tableRows(_ items: IndexSet) -> IndexSet { IndexSet(items.map { $0 + 1 }) }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count + 1 }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row > 0, row <= items.count else { return Self.edgeInset }
        return height(ofItem: row - 1)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row > 0, row <= items.count else { return nil }
        counters.viewRequests += 1
        let index = row - 1
        if case .bottom = items[index] { return nil }
        let id = items[index].id
        switch kind(ofItem: index) {
        case .drawn(let layout), .waiting(.some(let layout)): return drawnCell(layout, id: id)
        case .waiting(.none):
            counters.placeholders += 1
            return placeholderCell(tableView)
        case .hosted: break
        }
        if case .row = items[index] { layouts.hosted.insert(id) }
        // Far from the viewport (an accessibility walk asks for every row): no hosted row until it comes near.
        if prepared[id] == nil, !tableView.rect(ofRow: row).intersects(nearViewport) {
            counters.placeholders += 1
            return placeholderCell(tableView)
        }
        unmeasurable.remove(id)
        let cell = prepared.removeValue(forKey: id) ?? dequeueCell()
        if cell.rootView.item.id != id { cell.reported = nil }
        cell.rootView = content(for: index)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        scheduleChromeRefresh()
        // A row that shows unmeasured (scrolled faster than the prefetch, or a jump) is measured on the next turn; a
        // placeholder never is.
        guard row > 0, row <= items.count, !(rowView.view(atColumn: 0) is TranscriptPlaceholderCell), needsMeasure(row - 1) else {
            return
        }
        scheduleHeightPass(for: items[row - 1].id)
    }

    // MARK: Heights

    private func height(ofItem index: Int) -> Double {
        let item = items[index]
        if case .bottom = item { return Self.edgeInset }
        switch kind(ofItem: index) {
        case .drawn(let layout), .waiting(.some(let layout)): return layout.height(expansion(of: layout))
        case .waiting(.none), .hosted: break
        }
        let width = width
        if let measured = cache.height(forID: item.id, version: versions[index], width: width) { return measured }
        // Keyed by the width the content wraps at, so the widths the table passes through on its way to its frame (zero
        // first: estimated at the conversation column) and any above the column share one estimate.
        let contentWidth = RowHeightEstimator.contentWidth(forColumn: width > 0 ? width : Double(ContentWidth.conversation))
        if let estimate = estimates.height(forID: item.id, version: versions[index], width: contentWidth) { return estimate }
        counters.estimates += 1
        let estimate = RowHeightEstimator.height(for: item, contentWidth: contentWidth)
        estimates.store(estimate, forID: item.id, version: versions[index], width: contentWidth)
        return estimate
    }

    /// Item `index`'s measured height at the column width.
    func storeHeight(_ height: Double, ofItem index: Int) {
        cache.store(height, forID: items[index].id, version: versions[index], width: width)
    }

    func needsMeasure(_ index: Int) -> Bool {
        let item = items[index]
        if case .bottom = item { return false }
        if unmeasurable.contains(item.id) || !isHosted(index) { return false }
        return cache.height(forID: item.id, version: versions[index], width: width) == nil
    }

    /// The row's natural height at the column width: what its cell last laid out at, else measured by the cell that
    /// shows it (or will: a row measured before it scrolls in gets its cell now, and the table takes that cell when the
    /// row shows). Nil for a streaming row without a cell (its reader fills in only once shown) and for an unusable result.
    /// `fresh` skips the cell's last report (an expansion just changed what it lays out).
    func measure(_ index: Int, fresh: Bool = false) -> Double? {
        let item = items[index]
        let width = width
        guard width > 0, isHosted(index), !awaitsParse(index) else { return nil }
        let cell: TranscriptCell
        if let live = self.cell(forItem: index) {
            if !fresh, let reported = live.reported, reported.id == item.id, reported.version == versions[index],
               abs(reported.width - width) < 0.5 {
                return reported.height
            }
            cell = live
        } else {
            if case .row(let row) = item, row.isStreaming { return nil }
            cell = preparedCell(for: index)
        }
        counters.measurements += 1
        let fitting = Perf.transcript.withIntervalSignpost(Perf.Name.transcriptMeasure) { cell.fittingHeight(width: width) }
        onMeasure?()
        guard let height = fitting else {
            unmeasurable.insert(item.id)
            return nil
        }
        return height
    }

    /// A cell made ahead for a row about to show, kept until the table asks for that row's view.
    private func preparedCell(for index: Int) -> TranscriptCell {
        let id = items[index].id
        let cell = prepared[id] ?? dequeueCell()
        if prepared[id] == nil {
            if prepared.count >= Self.maxPreparedCells, let stale = farthestPreparedCell() { prepared[stale] = nil }
            prepared[id] = cell
        }
        let content = content(for: index)
        if cell.rootView.item.id != id || cell.rootView.version != content.version { cell.rootView = content }
        return cell
    }

    /// The prepared cell least likely to show soon: a row that is gone, else the one farthest from the viewport.
    private func farthestPreparedCell() -> String? {
        guard let tableView else { return prepared.keys.first }
        let visible = tableView.rows(in: tableView.visibleRect)
        let middle = visible.location + visible.length / 2
        func distance(_ id: String) -> Int { indexByID[id].map { abs($0 + 1 - middle) } ?? .max }
        return prepared.keys.max { distance($0) < distance($1) }
    }

    private func dequeueCell() -> TranscriptCell {
        if let cell = tableView?.makeView(withIdentifier: TranscriptCell.reuseIdentifier, owner: nil) as? TranscriptCell { return cell }
        counters.cellsMade += 1
        return TranscriptCell(rootView: .empty)
    }

    /// Opening while pinned: measures from the newest row up until the viewport is covered, then keeps the bottom.
    private func fillFromBottom() {
        guard let scrollView, width > 0 else { return }
        needsBottomFill = false
        let viewport = Double(scrollView.contentView.bounds.height)
        var covered = 0.0
        var changed = IndexSet()
        for index in items.indices.reversed() {
            if needsMeasure(index) {
                for text in markdown.pendingTexts(items[index]) { markdown.parseNow(text) }  // The first fill renders (#629).
            }
            if needsMeasure(index), let height = measure(index) {
                cache.store(height, forID: items[index].id, version: versions[index], width: width)
                changed.insert(index + 1)
            }
            covered += height(ofItem: index)
            if covered >= viewport { break }
        }
        changeHeights(changed)
        if changed.isEmpty { scrollToBottom(animated: false) }
    }

    /// Tells the table that rows changed height and keeps the anchor (or the bottom) in place, in one pass. With a
    /// `duration` (an expansion, not under Reduce Motion) the row views slide to their new frames; the table's row
    /// geometry, which the anchor and the bottom are kept against, is the new one at once.
    /// `collapses` (id → height lost) are rows an expansion toggle shrank: one holding the anchor keeps its bottom.
    func changeHeights(_ tableRows: IndexSet, duration: Double = 0, collapses: [String: Double] = [:]) {
        guard let tableView, !tableRows.isEmpty else { return }
        counters.heightChanges += 1
        let anchor = scroller.anchor(currentAnchor(), keepingBottomOf: collapses)
        isAdjusting = true
        if duration > 0 {
            counters.heightAnimations += 1
            counters.lastHeightAnimationDuration = duration
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                tableView.noteHeightOfRows(withIndexesChanged: tableRows)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.heightAnimationEnded() }
            }
        } else {
            withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: tableRows) }
        }
        fitDocument()
        restore(anchor, eligible: nil)
        isAdjusting = false
        observeGeometry()
        // Rows that shrank pull rows below into view without a scroll; `noteHeightOfRows` only moves their existing row
        // views, so one an accessibility walk left as a placeholder must be upgraded here.
        upgradePlaceholdersNearViewport()
        chromeHeightsChanged(animating: duration > 0)
    }

    /// An animated height change finished: the document and, while pinned, the bottom are checked against the final
    /// frames (the clip view may have clamped while the table resized).
    private func heightAnimationEnded() {
        chromeHeightAnimationEnded()
        guard tableView != nil, !isAnimatingScroll else { return }
        isAdjusting = true
        fitDocument()
        if scroller.pin.isPinned { scroll(to: bottomOffset) }
        isAdjusting = false
        observeGeometry()
    }

    /// A cell's row laid out at a new natural height.
    private func cellReported(_ size: CGSize, id: String, version: Int, cell: TranscriptCell?) {
        let index = indexByID[id].flatMap { versions[$0] == version ? $0 : nil }
        // A skeleton (or the streamed blocks) laid out: the row keeps its height until the parse lands (#629).
        if let index, !markdown.pendingTexts(items[index]).isEmpty { return }
        cell?.reported = (id, version, Double(size.width), Double(size.height))
        guard index != nil else { return }
        let height = Double(size.height)
        guard abs(Double(size.width) - width) < 0.5, height > 0, height.isFinite, height <= RowHeightCache.maxHeight else { return }
        if let cached = cache.height(forID: id, version: version, width: width), abs(cached - height) < 0.5 { return }
        cache.store(height, forID: id, version: version, width: width)
        scheduleHeightPass(for: id)
    }

    /// An expansion changed (`id` may be a nested row's or a derived key): the top-level row holding it re-measures.
    private func rowStateChanged(_ id: String) {
        let key = TranscriptRowState.owner(ofKey: id)
        let owner = rows.first { TranscriptRowState.ids(in: [$0]).contains(key) }
        guard let owner, let index = indexByID[owner.id] else { return }
        if cell(forItem: index) == nil { cache.invalidate(id: owner.id) }
        refreshDrawnCells(IndexSet(integer: index + 1), turning: !reduceMotion)  // drawn: other state now, height in the pass
        expansions[owner.id] = Date()
        scheduleHeightPass(for: owner.id)
    }

    /// Height changes land on the next run-loop turn, together (a cell reports from inside its own layout).
    func scheduleHeightPass(for id: String) {
        pendingHeightChanges.insert(id)
        guard !heightPassScheduled else { return }
        heightPassScheduled = true
        onNextTurn { $0.runHeightPass() }
    }

    private func runHeightPass() {
        heightPassScheduled = false
        counters.heightPasses += 1
        // Kept while Jump to latest animates (its heights may already be cached): the animation's end runs the pass.
        guard !isAnimatingScroll else { return }
        let ids = pendingHeightChanges
        pendingHeightChanges.removeAll()
        let expired = pacing.isScrolling ? pacing.budget() : nil
        var deferred: [String] = []
        defer { deferred.forEach(scheduleHeightPass) }
        let now = Date()
        expansions = expansions.filter { now.timeIntervalSince($0.value) < Self.expansionWindow }
        var changed = IndexSet()
        var animates = false
        var collapses: [String: Double] = [:]
        for id in ids {
            guard let index = indexByID[id] else { continue }
            // Measured afresh: the cell's last report may still be from before the expansion.
            let expanding = expansions[id] != nil
            if !expanding, let cell = cell(forItem: index), let reported = cell.reported, reported.id == id,
               reported.version == versions[index], abs(reported.width - width) < 0.5 {
                cache.store(reported.height, forID: id, version: versions[index], width: width)
            } else if expanding || needsMeasure(index) || cell(forItem: index) == nil {
                // While scrolling, a row past the tick's budget waits for the next pass; an expansion never does.
                if !expanding, expired?() == true {
                    deferred.append(id)
                    continue
                }
                if let height = measure(index, fresh: expanding) { cache.store(height, forID: id, version: versions[index], width: width) }
            }
            // The pass that moves an expanded row's height animates; one that leaves it (the layout hasn't caught up
            // yet) keeps it waiting for the cell's report.
            if expanding, let tableView {
                let shrink = Double(tableView.rect(ofRow: index + 1).height) - height(ofItem: index)
                if abs(shrink) >= 0.5 {
                    animates = true
                    expansions[id] = nil
                    if shrink > 0 { collapses[id] = shrink }
                }
            }
            changed.insert(index + 1)
        }
        changeHeights(changed, duration: animates ? Motion.toggleDuration(reduceMotion: reduceMotion) : 0, collapses: collapses)
        measureNearViewport(budget: expired)
    }

    /// How long an expansion waits for its row's height to change before that change no longer animates.
    static let expansionWindow = 1.0

    // MARK: Cells

    private func cell(forItem index: Int) -> TranscriptCell? { tableView?.view(atColumn: 0, row: index + 1, makeIfNecessary: false) as? TranscriptCell }

    private func content(for index: Int) -> TranscriptCellContent {
        let item = items[index]
        let version = versions[index]
        let report: (CGSize) -> Void = { [weak self] size in
            guard let self else { return }
            // Looked up at report time: rows above may have been inserted or removed since the cell was made.
            let cell = self.indexByID[item.id].flatMap { self.cell(forItem: $0) }
            self.cellReported(size, id: item.id, version: version, cell: cell?.rootView.item.id == item.id ? cell : nil)
        }
        return TranscriptCellContent(
            item: item, version: version, isLoadingOlder: isLoadingOlder, rowState: rowState,
            retry: retry == nil ? nil : { [weak self] in self?.retry?() },
            loadEarlier: { [weak self] in self?.loadEarlier() },
            openTask: openTask == nil ? nil : { [weak self] key in self?.openTask?(key) },
            taskKeys: taskKeys, messageActionContext: messageActionContext, providerInfo: providerInfo,
            linkPreviewer: linkPreviewer, transcriptAttachments: transcriptAttachments,
            transcriptFiles: transcriptFiles, markdownParses: markdown.parses, report: report
        )
    }

    /// Every cell that exists (shown, prefetched by the table, or prepared ahead) takes the new context, the chrome too.
    private func refreshCells() {
        chromeContextChanged()
        guard let tableView else { return }
        tableView.enumerateAvailableRowViews { _, row in
            guard row > 0, row <= items.count else { return }
            cell(forItem: row - 1)?.rootView = content(for: row - 1)
        }
        for (id, cell) in prepared {
            if let index = indexByID[id] { cell.rootView = content(for: index) }
        }
        refreshDrawnCells()  // drawn cells take Retry and the attachments source too
    }

    // MARK: Scrolling

    private var visibleTop: Double { Double(scrollView?.contentView.bounds.minY ?? 0) }

    private func top(ofItem index: Int) -> Double { Double(tableView?.rect(ofRow: index + 1).minY ?? 0) }

    /// The first visible item now, unless pinned (then nil: keep the bottom).
    private func currentAnchor() -> TranscriptScroller.Anchor? {
        guard !scroller.pin.isPinned, let tableView, !items.isEmpty else { return nil }
        let row = tableView.row(at: NSPoint(x: 0, y: visibleTop))
        let index = row < 1 ? (row == 0 ? 0 : items.count - 1) : min(row - 1, items.count - 1)
        return scroller.anchor(visibleTop: visibleTop, itemTops: [(items[index].id, top(ofItem: index))])
    }

    /// Scrolls so the anchor keeps its place (or to the bottom without one). `eligible` limits which rows may stand in
    /// for an anchor row that is gone.
    private func restore(_ anchor: TranscriptScroller.Anchor?, eligible: ((String) -> Bool)?) {
        guard let tableView, let scrollView else { return }
        // Jump to latest is on its way to the bottom and tracks it each step: jumping there now would jitter.
        if isAnimatingScroll && anchor == nil { return }
        var tops: [(id: String, top: Double)] = []
        if let anchor {
            if let index = indexByID[anchor.id] {
                tops = [(anchor.id, top(ofItem: index))]
            } else {
                for (index, item) in items.enumerated() where eligible?(item.id) ?? true { tops.append((item.id, top(ofItem: index))) }
            }
        }
        let offset = scroller.offset(
            restoring: anchor, itemTops: tops, contentHeight: Double(tableView.frame.height),
            viewportHeight: Double(scrollView.contentView.bounds.height)
        )
        scroll(to: offset)
    }

    private func scroll(to offset: Double) {
        guard let scrollView else { return }
        let clip = scrollView.contentView
        guard abs(Double(clip.bounds.minY) - offset) >= 0.5 else { return }
        counters.scrolls += 1
        let wasAdjusting = isAdjusting
        isAdjusting = true
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: offset))
        scrollView.reflectScrolledClipView(clip)
        isAdjusting = wasAdjusting
    }

    private var bottomOffset: Double {
        guard let tableView, let scrollView else { return 0 }
        return max(0, Double(tableView.frame.height - scrollView.contentView.bounds.height))
    }

    func scrollToBottom(animated: Bool) {
        guard let scrollView else { return }
        guard animated, !reduceMotion, scrollView.window != nil else {
            if isAnimatingScroll { endScrollAnimation() }
            scroll(to: bottomOffset)
            observeGeometry()
            return
        }
        // Stepped by a run-loop timer rather than the clip view's animator: the target (the bottom) can move while it
        // runs, and every step goes through `scroll(to:)`, so nothing mistakes it for the person's scrolling.
        scrollAnimation?.invalidate()
        isAnimatingScroll = true
        let start = visibleTop
        let began = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            // A coordinator gone without `dismantle` must not leave its timer firing.
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.stepScrollAnimation(from: start, began: began) }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollAnimation = timer
    }

    static let jumpDuration = 0.25

    private func stepScrollAnimation(from start: Double, began: Date) {
        counters.animationSteps += 1
        let progress = min(1, Date().timeIntervalSince(began) / Self.jumpDuration)
        let eased = 1 - pow(1 - progress, 3)
        // Only down, capped by the bottom: that can move up under it (a row inserted off screen is sized by the table's
        // own guess until it scrolls in).
        scroll(to: min(bottomOffset, max(visibleTop, start + (bottomOffset - start) * eased)))
        guard progress >= 1 else { return }
        endScrollAnimation()
        scroll(to: bottomOffset)
        observeGeometry()
        // Height changes that arrived while it animated (`runHeightPass` measures near the viewport too).
        runHeightPass()
    }

    /// Stops a Jump to latest. Height changes that waited for it get their pass however it ended (finished, cut short by
    /// a plain scroll to the bottom, or by the person scrolling).
    private func endScrollAnimation() {
        scrollAnimation?.invalidate()
        scrollAnimation = nil
        isAnimatingScroll = false
        scheduleLandingPassIfNeeded()
        if !pendingHeightChanges.isEmpty, !heightPassScheduled {
            heightPassScheduled = true
            onNextTurn { $0.runHeightPass() }
        }
    }

    /// The Jump to latest pill: follow again and scroll to the bottom, animated unless Reduce Motion is on.
    func jumpToLatest() {
        scroller.follow()
        loadEarlierAnchor = nil
        scrollToBottom(animated: true)
        publishPin()
    }

    private func geometry() -> TranscriptPin.Geometry {
        TranscriptPin.Geometry(
            offset: visibleTop, contentHeight: Double(tableView?.frame.height ?? 0),
            containerHeight: Double(scrollView?.contentView.bounds.height ?? 0)
        )
    }

    /// Records the geometry our own change left (no follow: we just placed it).
    private func observeGeometry() {
        _ = scroller.observe(geometry())
        publishPin()
    }

    private func publishPin() {
        let pinned = scroller.pin.isPinned
        guard pinned != publishedPinned else { return }
        publishedPinned = pinned
        onNextTurn { coordinator in
            guard let binding = coordinator.showsJumpToLatest, binding.wrappedValue == pinned else { return }
            withAnimation(Motion.toggle(reduceMotion: coordinator.reduceMotion)) { binding.wrappedValue = !pinned }
        }
    }

    @objc private func boundsDidChange(_ notification: Notification) {
        // Every scroll, ours too (Jump to latest's steps, keeping the anchor): what comes near must not stay blank.
        upgradePlaceholdersNearViewport()
        // Other rows in view (their strips), other rows under a still pointer.
        scheduleChromeRefresh()
        guard !isAdjusting else { return }
        let follow = scroller.observe(geometry())
        publishPin()
        // An animated scroll (Jump to latest) is already on its way down; following would cut it short.
        guard !isAnimatingScroll else { return }
        if follow { scrollToBottom(animated: false) }
        // The person's scrolling: measuring is time-boxed per tick, the rest (and rows further out) at idle (#629).
        measureNearViewport(budget: pacing.budget())
        pacing.scrolled { [weak self] expired in self?.measureNearViewport(budget: expired, reach: Self.idleReach) ?? false }
    }

    @objc private func frameDidChange(_ notification: Notification) {
        viewportHeightChanged()
        scheduleChromeRefresh()
        // A width change re-measures rows: at most one pass per turn while a live resize sends a frame change per step.
        guard abs(width - lastWidth) >= 0.5, !widthPassScheduled else { return }
        widthPassScheduled = true
        onNextTurn { $0.runWidthPass() }
    }

    /// The viewport got taller or shorter (something below the transcript grew or shrank, often animated, so once per
    /// frame): the clip view keeps its top, which keeps the anchor row in place but lets the bottom slide out of view.
    /// While pinned it goes back to the bottom now, inside the same layout pass, so no frame shows it elsewhere.
    private func viewportHeightChanged() {
        guard let scrollView else { return }
        let height = Double(scrollView.contentView.bounds.height)
        guard abs(height - lastViewportHeight) >= 0.5 else { return }
        lastViewportHeight = height
        guard !isAnimatingScroll else { return }
        if scroller.pin.isPinned {
            scroll(to: bottomOffset)
            observeGeometry()
        }
        // A taller viewport may show rows that weren't measured yet.
        measureNearViewport()
    }

    /// The width changed: every row's height is now an estimate at the new width until measured; the visible rows are
    /// measured now and the anchor (or the bottom) keeps its place.
    private func runWidthPass() {
        widthPassScheduled = false
        guard let tableView, let scrollView, width > 0 else { return }
        lastWidth = width
        tableView.sizeLastColumnToFit()
        let anchor = currentAnchor()
        var rows = IndexSet(integersIn: 0 ..< tableView.numberOfRows)
        if isInLiveResize {
            // Per resize step only the rows around the viewport; the rest when the resize ends.
            let visible = scrollView.contentView.bounds
            let window = tableView.rows(in: visible.insetBy(dx: 0, dy: -visible.height))
            rows = IndexSet(integersIn: window.lowerBound ..< window.upperBound)
            needsFullHeightNote = true
        } else {
            needsFullHeightNote = false
        }
        isAdjusting = true
        counters.widthNotedRows += rows.count
        withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: rows) }
        fitDocument()
        restore(anchor, eligible: nil)
        isAdjusting = false
        if needsBottomFill && scroller.pin.isPinned { fillFromBottom() }
        if !isInLiveResize && layouts.requestedPartially { layouts.requestedContext = nil }  // the rows the resize steps skipped
        requestLayoutsIfStale()
        measureNearViewport()
        observeGeometry()
    }

    /// The live resize ended: rows the resize steps skipped take their heights at the final width.
    func liveResizeEnded() {
        guard needsFullHeightNote, !widthPassScheduled else { return }
        runWidthPass()
    }

    @objc private func willStartLiveScroll(_ notification: Notification) {
        scroller.pin.userScrolling = true
        // The person takes over: a Jump to latest still on its way stops where it is.
        if isAnimatingScroll {
            endScrollAnimation()
            runHeightPass()
        }
    }

    @objc private func didEndLiveScroll(_ notification: Notification) { scroller.pin.userScrolling = false }

    // MARK: Load earlier

    /// The Load earlier button: stop following, load the older page, and keep the row that was first at the top.
    /// Returns the load (tests wait for it).
    @discardableResult func loadEarlier() -> Task<Void, Never>? {
        guard let loadOlder else { return nil }
        scroller.release()
        publishPin()
        loadEarlierFinished = false
        if let index = items.firstIndex(where: { if case .row = $0 { true } else { false } }) {
            loadEarlierAnchor = TranscriptScroller.Anchor(id: items[index].id, offsetFromTop: 0, top: top(ofItem: index))
        }
        return Task { [weak self] in
            // Nothing prepended (failure, stale page, cancellation): leave the scroll position alone.
            let loaded = await loadOlder()
            guard let self else { return }
            if !loaded {
                self.loadEarlierAnchor = nil
            } else if self.loadEarlierAnchor != nil {
                self.loadEarlierFinished = true
            }
        }
    }

    // MARK: Test hooks

    // Package tests only: see what the table did, force what the system decides (Reduce Motion, live resize).
    var counters = Counters()

    /// Replaces the environment's Reduce Motion when set (the system setting must not decide a test).
    var reduceMotionOverride: Bool?

    /// Replaces the scroll view's `inLiveResize` when set (a test can't start a live resize).
    var liveResizeOverride: Bool?

    /// Runs after each `fittingHeight` (a test's clock moves as if measuring took time).
    var onMeasure: (() -> Void)?

    /// A row's height measured off screen at `width` (tests compare it with the estimate).
    func measuredHeight(of row: TranscriptRow, width: Double) -> Double? {
        TranscriptCell(rootView: TranscriptCellContent(
            item: .row(row), version: 0, isLoadingOlder: false, rowState: rowState, retry: nil, loadEarlier: {}, openTask: nil,
            taskKeys: [:], messageActionContext: messageActionContext, providerInfo: providerInfo,
            linkPreviewer: linkPreviewer, transcriptAttachments: transcriptAttachments,
            transcriptFiles: transcriptFiles, markdownParses: markdown.parses, report: nil
        )).fittingHeight(width: width)
    }
}
#endif
