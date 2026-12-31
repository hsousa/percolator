#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI

/// The transcript's macOS container: an `NSScrollView` around a single-column, view-based `NSTableView` whose rows are
/// drawn cells over layouts built off main (ADR 0014): a row's height is its layout's, never measured, and a row whose
/// layout hasn't landed yet keeps the one it last drew (else a placeholder height) until it does. `TranscriptScroller`
/// keeps the bottom (pinned) or the first visible row in place through every change.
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
    /// Where the agent's transcript was left (#795): kept when the table leaves the agent, restored when it shows it.
    let memory: TranscriptMemory?
    /// The row a jump found, to scroll to once.
    var reveal: TranscriptReveal?
    /// How far the composer covers the scroll view's bottom (#1105): added to the bottom spacer, the scroller ends above it.
    var obscuredBottom = 0.0
    /// Mirrors "not pinned" and the pill's visibility for the pill (#850); written on the next run-loop turn, never
    /// during an update.
    @Binding var jumpPill: JumpPillState.Mirror

    func makeCoordinator() -> TranscriptTableCoordinator { TranscriptTableCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView(switchProbe: context.environment.sessionSwitchProbe)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        context.environment.composerTypeAheadLink?.transcript = scrollView
        coordinator.core.jumpPill = $jumpPill
        coordinator.core.environmentReducesMotion = context.environment.accessibilityReduceMotion
        coordinator.textMotion = context.environment.textMotion
        coordinator.setObscuredBottom(obscuredBottom)
        coordinator.setPanesResizing(context.environment.panesResizing)
        coordinator.update(TranscriptTableCoordinator.Input(
            rows: rows, isTurnActive: isTurnActive, retry: retry, showsLoadEarlier: showsLoadEarlier,
            isLoadingOlder: isLoadingOlder, loadOlder: loadOlder, followRequest: followRequest, jumpRequest: jumpRequest,
            memory: memory, openTask: context.environment.openTask, taskKeys: context.environment.taskKeysByToolUse,
            openLanding: context.environment.openLanding, archiveLanded: context.environment.archiveLanded,
            loadToolResults: context.environment.loadToolResults,
            diffOpener: context.environment.diffOpener,
            messageActionContext: context.environment.messageActionContext, providerInfo: context.environment.providerInfo,
            linkPreviewer: context.environment.linkPreviewer,
            transcriptAttachments: context.environment.transcriptAttachments,
            transcriptFiles: context.environment.transcriptFiles,
            transcriptLayouts: context.environment.transcriptLayouts,
            catchesUp: context.environment.transcriptCatchesUp,
            pendingQuestionHost: context.environment.pendingQuestionHost, reveal: reveal,
            foldsTurns: context.environment.transcriptFoldsTurns, fillsView: context.environment.transcriptFillsView, cutTurn: context.environment.transcriptCutTurn,
            turnStartedAt: context.environment.transcriptTurnStartedAt,
            commands: context.environment.knownCommands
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

/// The table's data source and delegate: the NSTableView adapter over the shared `TranscriptHostCore` (#983), which
/// holds the items, layouts, pin and decisions; this side measures and moves the table (`TranscriptViewport`) and owns
/// what only AppKit has (cells, chrome, wake, the geometry check, the fade mask, the text selection, hosted rows).
/// Table row 0 is a fixed spacer (the transcript's top inset); item `i` is table row `i + 1`, and the last item is the
/// `bottom` spacer.
@MainActor
final class TranscriptTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, TranscriptMemoryHolder {
    struct Input {
        var rows: TranscriptRows
        var isTurnActive: Bool
        var retry: (() -> Void)?
        var showsLoadEarlier: Bool
        var isLoadingOlder: Bool
        var loadOlder: (@MainActor @Sendable () async -> Bool)?
        var followRequest: Int
        var jumpRequest: Int
        var memory: TranscriptMemory?
        var openTask: ((String) -> Void)?
        var taskKeys: [String: String]
        var openLanding: ((LandingSummary) -> Void)?
        var archiveLanded: (@MainActor () -> Void)?
        /// Fetches left-out tool results (#1704).
        var loadToolResults: LeftOutResults.Loader?
        /// Open in Diff Tab for a diff block (#851); nil: no button, and no root for the layout.
        var diffOpener: DiffOpener?
        var messageActionContext: MessageActionContext
        var providerInfo: ProviderInfo?
        var linkPreviewer: LinkPreviewer?
        var transcriptAttachments: TranscriptAttachments?
        var transcriptFiles: TranscriptFiles?
        var transcriptLayouts: TranscriptLayoutSource?
        /// The rows catch up on what a warm agent got while no view showed it (#637): shown as a first fill would.
        var catchesUp = false
        /// What the hosted pending question rows need (#939); nil: they show nothing.
        var pendingQuestionHost: PendingQuestionHost?
        var reveal: TranscriptReveal?
        /// Each turn's work folds under its prompt (#1508, `transcriptFoldsTurns`).
        var foldsTurns = false
        /// Rows shorter than the view load older pages by themselves (#1704, `transcriptFillsView`).
        var fillsView = false
        /// The turn the rows start inside (#1610, `transcriptCutTurn`).
        var cutTurn: CutTurn?
        /// When the running turn began (#1668, `transcriptTurnStartedAt`).
        var turnStartedAt: Date?
        /// The commands prompts tint (#1712, `knownCommands`).
        var commands = KnownCommands()
    }

    typealias Counters = TranscriptHostCore.Counters
    typealias RowKind = TranscriptHostCore.RowKind
    typealias LayoutState = TranscriptHostCore.LayoutState

    /// The shared state and decisions (#983).
    let core: TranscriptHostCore

    var reduceMotion: Bool { core.reduceMotion }
    /// Text arriving animates (`EnvironmentValues.textMotion`, #233): off under `-UITesting`.
    var textMotion: Bool {
        get { core.textMotion }
        set { core.textMotion = newValue }
    }

    private(set) var retry: (() -> Void)?
    private var loadOlder: (@MainActor @Sendable () async -> Bool)?
    private(set) var openTask: ((String) -> Void)?
    private(set) var openLanding: ((LandingSummary) -> Void)?
    private var archiveLanded: (@MainActor () -> Void)?
    /// The latest landed card's Archive Session (#1632), through the coordinator as every action.
    var landingArchive: LandingArchive? {
        guard archiveLanded != nil, let row = core.archivableLanding else { return nil }
        return LandingArchive(row: row) { [weak self] in self?.archiveLanded?() }
    }
    private(set) var taskKeys: [String: String] = [:]
    private(set) var commands = KnownCommands()
    private(set) var diffOpener: DiffOpener?
    private(set) var messageActionContext = MessageActionContext()
    private(set) var providerInfo: ProviderInfo?
    private(set) var linkPreviewer: LinkPreviewer?
    private(set) var transcriptAttachments: TranscriptAttachments?, transcriptFiles: TranscriptFiles?
    /// The pending question rows' hosted cells (#939, `TranscriptPendingQuestionCell`).
    var pendingQuestions = PendingQuestionCells()
    /// Drawn rows' chrome (#739, `TranscriptTable+Chrome.swift`); their text selection (#740), outliving the cells.
    var chrome = ChromeState()
    private(set) lazy var textSelection = makeTextSelection()
    private var isLoadingOlder = false
    var linksFiles: Bool { transcriptFiles != nil }

    private(set) weak var tableView: TranscriptTableView?
    private(set) weak var scrollView: NSScrollView?
    /// A vertical wheel over a code block scrolls the transcript (#550).
    let wheelRouter = TranscriptWheelRouter()
    /// The pinned view's slide frames (#233, `TranscriptHostCore+Follow`).
    var followLink: CADisplayLink?
    /// A turn fold's change (#1508): what was in view before it, then the pictures playing it.
    var foldPicture: NSImage?
    var foldSlide: TranscriptFoldSlideView?
    private var lastWidth = 0.0
    private var widthPassScheduled = false
    /// A pane drag resizes the transcript (`setPanesResizing`): treated as a live resize.
    private(set) var panesResizing = false
    /// A live resize noted only the rows around the viewport.
    var needsFullHeightNote = false

    /// Ends the session switch this transcript was made (or retargeted) for once it has drawn rows (#626, #793).
    private var switchWatch: SessionSwitchWatch
    /// Whether a window shows now (its occlusion state; tests inject it), and whether the table's window did when last
    /// told (#888, `TranscriptTable+Wake`).
    var isWindowVisible: (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }
    var windowVisible = false
    /// The window whose occlusion the table follows.
    weak var observedWindow: NSWindow?
    var geometryCheck = GeometryCheckState()  // #944, `TranscriptTable+Geometry`
    var highlightView: TranscriptHighlightView?  // #871, `TranscriptTable+Highlight`

    init(switchProbe: SessionSwitchProbe = .shared, layoutStore: TranscriptLayoutStore? = nil) {
        core = TranscriptHostCore(layoutStore: layoutStore)
        switchWatch = SessionSwitchWatch(probe: switchProbe)
        super.init()
        core.viewport = self
        core.memoryHolderOverride = self
        core.onTurnFoldToggle = { [weak self] in self?.refold() }
    }

    /// The last update's input: a turn fold opened or closed updates again with it (#1508).
    private var lastInput: Input?

    private func refold() {
        if let lastInput { update(lastInput) }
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
        wheelRouter.wantsScrollUp = { [weak self] in (self?.core.visibleTop ?? 1) <= 0 }
        wheelRouter.onScrollUp = { [weak self] in self?.core.pulledUpAtTop() }
        wheelRouter.start()
        return scrollView
    }

    func dismantle() {
        Perf.client.emitEvent(Perf.Name.viewTeardown, "transcript")
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification,
            NSScrollView.willStartLiveScrollNotification, NSScrollView.didEndLiveScrollNotification,
        ]
        for name in names { center.removeObserver(self, name: name, object: nil) }
        stopObservingWindow()
        geometryCheck.afterSwitch?.cancel()
        endChromeScroll()
        core.close()
        wheelRouter.stop()
        chrome.pointerInWindow = nil
        linkPreviewer?.hover.hover(nil, by: self)
    }

    // MARK: Updates

    func update(_ input: Input) {
        lastInput = input
        let signpost = Perf.transcript.beginInterval(Perf.Name.transcriptUpdate, id: Perf.transcript.makeSignpostID())
        defer { Perf.transcript.endInterval(Perf.Name.transcriptUpdate, signpost) }
        counters.updates += 1
        // Another agent (ADR 0016): everything below runs as a new table's first update.
        let retargets = core.hasUpdated && input.transcriptLayouts?.agent != core.layoutSource?.agent
        if retargets { retarget() }
        let leading = input.showsLoadEarlier && input.loadOlder != nil ? 1 : 0
        let begun = core.begin(TranscriptHostCore.Update(
            rows: core.foldTurns(input.rows, isTurnActive: input.isTurnActive, folds: input.foldsTurns,
                                  turnStartedAt: input.turnStartedAt, cut: input.cutTurn),
            isTurnActive: input.isTurnActive, followRequest: input.followRequest,
            jumpRequest: input.jumpRequest, memory: input.memory, catchesUp: input.catchesUp, showsLoadEarlier: leading == 1,
            reveal: input.reveal))
        if !input.rows.isEmpty { switchWatch.mark(.transcriptFill) }
        // Before anything below queues a run-loop block: the switch ends ahead of them (#785).
        let endsSwitch = switchWatch.firstRows(!input.rows.isEmpty)
        if endsSwitch, let scrollView { switchWatch.endWithCommit(of: scrollView) }

        let contextChanged = input.isLoadingOlder != isLoadingOlder || (input.retry == nil) != (retry == nil)
            || (input.openTask == nil) != (openTask == nil) || (input.openLanding == nil) != (openLanding == nil) || input.taskKeys != taskKeys
            || input.commands != commands
            || (input.archiveLanded == nil) != (archiveLanded == nil)
            || (input.loadToolResults == nil) != (core.loadToolResults == nil)
            || input.diffOpener?.root != diffOpener?.root
            || input.providerInfo != providerInfo
            || input.messageActionContext.reader !== messageActionContext.reader
            || input.linkPreviewer !== linkPreviewer || input.transcriptAttachments !== transcriptAttachments
            || input.transcriptFiles !== transcriptFiles
            || input.messageActionContext.queue?.revision != messageActionContext.queue?.revision
            || input.messageActionContext.fork?.revision != messageActionContext.fork?.revision
        retry = input.retry
        loadOlder = input.loadOlder
        openTask = input.openTask
        openLanding = input.openLanding
        archiveLanded = input.archiveLanded
        taskKeys = input.taskKeys
        commands = input.commands
        diffOpener = input.diffOpener
        providerInfo = input.providerInfo
        if input.linkPreviewer !== linkPreviewer { linkPreviewer?.hover.hover(nil, by: self) }  // its bubble: not ours now
        linkPreviewer = input.linkPreviewer
        transcriptAttachments = input.transcriptAttachments
        transcriptFiles = input.transcriptFiles
        messageActionContext = input.messageActionContext
        isLoadingOlder = input.isLoadingOlder
        core.loadOlder = input.loadOlder
        core.loadToolResults = input.loadToolResults
        core.isLoadingOlder = input.isLoadingOlder
        core.fillsShortViews = input.fillsView
        core.layoutSource = input.transcriptLayouts
        core.linksFiles = linksFiles
        core.providerInfo = providerInfo
        core.diffRoot = diffOpener?.root
        pendingQuestions.host = input.pendingQuestionHost  // before the rows: a cell made for them shows it
        // Folded again: a resumed agent's open folds are restored in `begin`.
        let rows = core.foldTurns(input.rows, isTurnActive: input.isTurnActive, folds: input.foldsTurns,
                                  turnStartedAt: input.turnStartedAt, cut: input.cutTurn)
        let diff = core.applyRows(rows, leading: leading, replacing: retargets, resuming: begun.resumed)
        updatePendingQuestions()
        core.rowsApplied()
        // A full replace reloaded every cell with this context already: only the chrome is left to tell.
        if contextChanged, diff.isFullReplace { chromeContextChanged() } else if contextChanged { refreshCells() }
        core.requestLayoutsIfStale()
        core.finish(begun, diff: diff)
        scheduleChromeRefresh()
        if endsSwitch { switchWatch.endAfterCommit() }
    }

    /// The table is shown another agent (ADR 0016, #793): the core starts over (`TranscriptHostCore.retarget`) and so
    /// does what only the table holds (the switch watch, hosted rows, the text selection, hover, the geometry log).
    private func retarget() {
        core.retarget()
        switchWatch = SessionSwitchWatch(probe: switchWatch.probe)
        switchWatch.mark(.transcriptMake)
        needsFullHeightNote = false
        for cell in pendingQuestions.cells.values { cell.removeFromSuperview() }
        pendingQuestions.cells.removeAll()
        textSelection.select(nil)
        resetChrome()
        geometryRetargeted()
    }

    static func tableRows(_ items: IndexSet) -> IndexSet { IndexSet(items.map { $0 + 1 }) }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count + 1 }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row == 0 { return core.topInset }
        guard row <= items.count else { return TranscriptHostCore.endSpacer }
        return height(ofItem: row - 1)
    }

    /// Table row `row`'s gap under its content (`TranscriptHostCore.gap(belowItem:)`), inside its row and cell.
    func gap(ofTableRow row: Int) -> Double { row > 0 ? core.gap(belowItem: row - 1) : 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row > 0, row <= items.count else { return nil }
        counters.viewRequests += 1
        let index = row - 1
        switch items[index] {
        case .bottom: return nil
        case .loadEarlier: return loadEarlierCell(tableView)
        case .row: break
        }
        switch kind(ofItem: index) {
        case .hosted(let pending): return pendingQuestionCell(pending)
        case .drawn(let layout), .waiting(.some(let layout)): return drawnCell(layout, id: items[index].id)
        case .waiting(.none):
            counters.placeholders += 1
            return placeholderCell(tableView)
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: TranscriptTableRowView.reuseIdentifier, owner: nil) as? TranscriptTableRowView
            ?? TranscriptTableRowView(frame: .zero)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) { scheduleChromeRefresh() }

    // MARK: Cells

    /// The Load earlier row's cell (reused, else made), showing whether a page loads.
    private func loadEarlierCell(_ tableView: NSTableView) -> TranscriptLoadEarlierCell {
        let cell = tableView.makeView(withIdentifier: TranscriptLoadEarlierCell.reuseIdentifier, owner: nil)
            as? TranscriptLoadEarlierCell ?? TranscriptLoadEarlierCell(frame: .zero)
        configure(cell)
        return cell
    }

    func configure(_ cell: TranscriptLoadEarlierCell) {
        cell.isLoading = isLoadingOlder
        cell.onPress = { [weak self] in self?.loadEarlier() }
    }

    /// Every cell that exists takes the new context (Retry, attachments, a page loading), the chrome too.
    private func refreshCells() {
        chromeContextChanged()
        guard let tableView else { return }
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? TranscriptLoadEarlierCell)?.isLoading = isLoadingOlder
        }
        refreshDrawnCells()
    }

    // MARK: Scrolling

    /// How far the composer covers the scroll view's bottom (#1105): the bottom spacer grows by it and the scroller
    /// ends above it, so the last row rests above the bubble and scrolls under it.
    func setObscuredBottom(_ inset: Double) {
        let inset = max(0, inset.rounded())
        guard inset != core.obscuredBottom else { return }
        scrollView?.scrollerInsets.bottom = inset
        _ = core.setObscuredBottom(inset)
    }

    @objc private func boundsDidChange(_ notification: Notification) {
        // Every scroll, ours too: other rows in view (their strips), other rows under a still pointer.
        if !core.isAdjusting { chromeScrolled() }
        scheduleChromeRefresh()
        core.scrolled()
        // Scrolled during a resize: rows coming into view lay out at its width (nothing else asks for them until it ends).
        if isInLiveResize { core.layOutInView(waiting: .zero) }
    }

    @objc private func frameDidChange(_ notification: Notification) {
        core.viewportHeightChanged()
        scheduleChromeRefresh()
        guard abs(width - lastWidth) >= 0.5 else { return }
        // A resize step lays the rows in view out at once, so the frame showing the new width shows them rewrapped;
        // any other width change takes its pass on the next turn (once, however many frame changes it sends).
        if isInLiveResize {
            runWidthPass()
        } else if !widthPassScheduled {
            widthPassScheduled = true
            onNextTurn { if $0.widthPassScheduled { $0.runWidthPass() } }
        }
    }

    /// The width the rows are sized at: the last width pass's (before the first, the clip's). A width change takes effect
    /// in its pass, never before (#1241: the clip posts its frame change after the table already resized and asked for
    /// cells, and the pass runs a turn later; rows read in between took the new column's layouts in rows the table held
    /// at the old heights, a wide layout drawn in a 32 pt row).
    var sizedWidth: Double { lastWidth > 0 ? lastWidth : width }

    /// The width changed: rows take their layouts at the new column (each keeps the one it drew until its own lands) and
    /// the anchor (or the bottom) keeps its place.
    private func runWidthPass() {
        widthPassScheduled = false
        guard let tableView, let scrollView, width > 0 else { return }
        lastWidth = width
        core.holdableReply = nil  // rows rewrapping move the reply: nothing arrived to stop at
        tableView.sizeLastColumnToFit()
        let anchor = currentAnchor()
        var rows = IndexSet(integersIn: 0 ..< tableView.numberOfRows)
        if isInLiveResize {
            // The rows in view rewrap in this step's frame (any other width change: as their layouts land).
            core.layOutInView(waiting: core.resizeStepBudget)
            // Per resize step only the rows around the viewport; the rest when the resize ends.
            let visible = scrollView.contentView.bounds
            let window = tableView.rows(in: visible.insetBy(dx: 0, dy: -visible.height))
            rows = IndexSet(integersIn: window.lowerBound ..< window.upperBound)
            needsFullHeightNote = true
        } else {
            needsFullHeightNote = false
            // The rows in view leave their steps in this frame.
            if core.endSteps() { settleSteps() }
        }
        core.isAdjusting = true
        counters.widthNotedRows += rows.count
        noteGeometryChange("width \(width) \(rows.count) rows")
        core.stayInsideShrinkingDocument(IndexSet(rows.compactMap { $0 >= 1 && $0 <= items.count ? $0 - 1 : nil }))
        withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: rows) }
        fitDocument()
        core.restore(anchor, eligible: nil)
        core.isAdjusting = false
        // Rows the new heights brought into view (a widening shortens rows above): started, landing after the step.
        if isInLiveResize { core.layOutInView(waiting: .zero) }
        if !isInLiveResize && core.layouts.requestedPartially { core.layouts.requestedContext = nil }  // the rows the resize steps skipped
        core.requestLayoutsIfStale()
        core.observeGeometry()
    }

    /// The live resize ended: rows the resize steps skipped take their heights at the final width.
    func liveResizeEnded() {
        // Rows that stepped take their heights too, whatever the width did (#1696).
        guard needsFullHeightNote || core.layouts.dragRest != nil, !widthPassScheduled else { return }
        runWidthPass()
    }

    /// A divider drag's steps ended: the rows in view lay out at the column's width and fill their rows again.
    private func settleSteps() {
        core.layOutInView(waiting: core.resizeStepBudget)
        tableView?.enumerateAvailableRowViews { rowView, _ in (rowView as? TranscriptTableRowView)?.fitCell() }
    }

    /// A pane beside the transcript is being dragged (`\.panesResizing`): its width steps are a live resize's.
    func setPanesResizing(_ resizing: Bool) {
        guard resizing != panesResizing else { return }
        panesResizing = resizing
        if resizing { core.beginSteps() }
        // After this update: the drag's last width step may still be on its way.
        if !resizing { onNextTurn { $0.liveResizeEnded() } }
    }

    @objc private func willStartLiveScroll(_ notification: Notification) { core.liveScrollStarted() }

    @objc private func didEndLiveScroll(_ notification: Notification) { core.liveScrollEnded() }

    // MARK: Load earlier

    /// The Load earlier button: stop following, load the older page, and keep the row that was first at the top.
    /// Returns the load (tests wait for it).
    @discardableResult func loadEarlier() -> Task<Void, Never>? { core.loadEarlier(loadOlder) }

    // MARK: Test hooks

    /// Replaces the environment's Reduce Motion when set (the system setting must not decide a test).
    var reduceMotionOverride: Bool? {
        get { core.reduceMotionOverride }
        set { core.reduceMotionOverride = newValue }
    }

    /// Replaces the scroll view's `inLiveResize` when set (a test can't start a live resize).
    var liveResizeOverride: Bool?
}
#endif
