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
    /// How far the scroll view runs under a top bar (#886): added to the top spacer, the scroller starts below it.
    var obscuredTop = 0.0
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
        coordinator.jumpPill = $jumpPill
        coordinator.environmentReducesMotion = context.environment.accessibilityReduceMotion
        coordinator.textMotion = context.environment.textMotion
        coordinator.setObscuredTop(obscuredTop)
        coordinator.update(TranscriptTableCoordinator.Input(
            rows: rows, isTurnActive: isTurnActive, retry: retry, showsLoadEarlier: showsLoadEarlier,
            isLoadingOlder: isLoadingOlder, loadOlder: loadOlder, followRequest: followRequest, jumpRequest: jumpRequest,
            memory: memory, openTask: context.environment.openTask, taskKeys: context.environment.taskKeysByToolUse,
            diffOpener: context.environment.diffOpener,
            messageActionContext: context.environment.messageActionContext, providerInfo: context.environment.providerInfo,
            linkPreviewer: context.environment.linkPreviewer,
            transcriptAttachments: context.environment.transcriptAttachments,
            transcriptFiles: context.environment.transcriptFiles,
            transcriptLayouts: context.environment.transcriptLayouts,
            catchesUp: context.environment.transcriptCatchesUp,
            pendingQuestionHost: context.environment.pendingQuestionHost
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
        /// Open in Diff Pane for a diff block (#851); nil: no button, and no root for the layout.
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
    }

    /// The top spacer's height and the bottom item's: with a message row's own `TranscriptRowInsets.standard` above and
    /// below, the content starts and ends `Spacing.xl` from the edges (a tool line or thought at an edge, 3 pt closer).
    static let edgeInset = Double(Spacing.xl - Spacing.l / 2)
    /// The least a live resize lays out above and below the viewport per step.
    static let prefetchMargin = 240.0

    var jumpPill: Binding<JumpPillState.Mirror>?
    /// Reduce Motion as the environment says.
    var environmentReducesMotion = false
    var reduceMotion: Bool { reduceMotionOverride ?? environmentReducesMotion }
    /// Text arriving animates (`EnvironmentValues.textMotion`, #233): off under `-UITesting`.
    var textMotion = true
    /// Streamed chunks fade in and the pinned view slides to follow (`Motion.animatesText`).
    var animatesText: Bool { Motion.animatesText(reduceMotion: reduceMotion, textMotion: textMotion) }

    private var store = TranscriptItemStore()
    var items: [TranscriptItem] { store.items }
    var versions: [Int] { store.versions }
    var indexByID: [String: Int] { store.indexByID }
    private(set) var rows = TranscriptRows()
    /// The generation of the rows applied last and whether Load earlier led them: the next rows' change hint applies
    /// only on top of exactly those (#628).
    private var appliedGeneration = 0, appliedLeading = 0
    private(set) var retry: (() -> Void)?
    private var loadOlder: (@MainActor @Sendable () async -> Bool)?
    private(set) var openTask: ((String) -> Void)?
    private(set) var taskKeys: [String: String] = [:]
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

    /// The agent's layouts (ADR 0014); nil: `ownLayoutStore`.
    private(set) var layoutSource: TranscriptLayoutSource?
    /// Used without a source: `init`'s (tests: one laying out nothing keeps rows waiting), else its own.
    private(set) lazy var ownLayoutStore = givenLayoutStore ?? TranscriptLayoutStore()
    private let givenLayoutStore: TranscriptLayoutStore?
    /// What rows showed and asked for (`TranscriptTable+Layouts.swift`).
    var layouts = LayoutState()

    private(set) var scroller = TranscriptScroller()
    let rowState = TranscriptRowState()

    private(set) weak var tableView: TranscriptTableView?
    private(set) weak var scrollView: NSScrollView?
    /// A vertical wheel over a code block scrolls the transcript (#550).
    let wheelRouter = TranscriptWheelRouter()

    private var hasUpdated = false
    /// Content rows shown (not only the activity line; a new session's first prompt under it isn't a send), or a send
    /// from this surface (a follow request) before them: until then nothing enters live.
    private var hasFilled = false, sentBeforeFill = false
    /// The requests of the last update (readable: tests check a request reached the table).
    private(set) var lastFollowRequest = 0
    private(set) var lastJumpRequest = 0
    private var lastTurnActive = false
    private var lastPromptID: String?
    /// The shown agent's memory (#795): written when the table leaves the agent (`keepInMemory`).
    private(set) var memory: TranscriptMemory?
    /// Set by Load earlier: the row that was first keeps the top once older rows land above it.
    private var loadEarlierAnchor: TranscriptScroller.Anchor?
    /// The load returned true: the next update is the last that may use `loadEarlierAnchor`.
    private var loadEarlierFinished = false
    /// Our own scrolling and height changes: bounds changes they cause are not the person's.
    var isAdjusting = false
    var isAnimatingScroll = false
    var scrollAnimation: Timer?
    /// The update under way may slide a pinned view to rows it adds (#233): not a first update.
    private var commitSlides = false
    /// Ids of rows inserted live into a following table, until their cell takes them (#856: a reply sweeps in, a sent
    /// prompt springs in). Loaded history, a retarget's rows and rows added to a reading position never enter.
    var enteringLive: Set<String> = []
    /// Ids of rows a catch-up (`Input.catchesUp`) added or changed, until their current layout shows: drawn as laid
    /// out, never fading in from what the cell showed before.
    var quietRows: Set<String> = []
    /// The last update was a catch-up (`Input.catchesUp`): until the next one, landings snap and a follow never stops at a tall reply.
    private(set) var isCatchingUp = false
    /// The pinned view sliding to a new bottom (#233, `TranscriptTable+Follow`), its frames, and its clock (tests).
    var bottomFollow = ScrollFollow()
    var followLink: CADisplayLink?
    var followClock: any Clock<Duration> = ContinuousClock() {
        didSet { followNow = MotionTime.elapsed(on: followClock) }
    }
    var followNow: () -> Duration = MotionTime.elapsed(on: ContinuousClock())
    /// The bottom spacer's transient extra height after a collapse while pinned (#913): only shrinks, see
    /// `TranscriptBottomPadding`. Cleared by `retarget`.
    var bottomPadding = TranscriptBottomPadding()
    private(set) var publishedPinned = true
    /// What the pill was last told (#850).
    private(set) var publishedPill = JumpPillState.Mirror()
    private var lastWidth = 0.0
    private var lastViewportHeight = 0.0
    var pendingHeightChanges = Set<String>()
    /// Rows whose expansion changed, and when: the height pass that moves their height animates it.
    var expansions: [String: Date] = [:]
    var heightPassScheduled = false
    private var widthPassScheduled = false
    /// A live resize noted only the rows around the viewport.
    private var needsFullHeightNote = false

    /// Ends the session switch this transcript was made (or retargeted) for once it has drawn rows (#626, #793).
    private var switchWatch: SessionSwitchWatch
    /// Bumped by each retarget: work begun for an earlier agent (a landing, a Load earlier, a height animation) checks
    /// it and does nothing.
    private(set) var agentEpoch = 0
    /// Animated height changes not yet ended, whichever agent started them: the table settles their rows' geometry at
    /// the end, so a retarget meanwhile reloads (#816).
    var heightAnimationsRunning = 0
    /// Whether a window shows now (its occlusion state; tests inject it), and whether the table's window did when last
    /// told (#888, `TranscriptTable+Wake`).
    var isWindowVisible: (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }
    var windowVisible = false
    /// The window whose occlusion the table follows.
    weak var observedWindow: NSWindow?
    var geometryCheck = GeometryCheckState()  // #944, `TranscriptTable+Geometry`

    init(switchProbe: SessionSwitchProbe = .shared, layoutStore: TranscriptLayoutStore? = nil) {
        givenLayoutStore = layoutStore
        switchWatch = SessionSwitchWatch(probe: switchProbe)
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
        Perf.client.emitEvent(Perf.Name.viewTeardown, "transcript")
        keepInMemory()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification,
            NSScrollView.willStartLiveScrollNotification, NSScrollView.didEndLiveScrollNotification,
        ]
        for name in names { center.removeObserver(self, name: name, object: nil) }
        stopObservingWindow()
        endScrollAnimation()
        stopFollow()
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
        // Another agent (ADR 0016): everything below runs as a new table's first update.
        let retargets = hasUpdated && input.transcriptLayouts?.agent != layoutSource?.agent
        if retargets { retarget() }
        // The first update for this agent (a new table, or retargeted): where it was left, before its rows are applied.
        var resumed: TranscriptScroller.Anchor?
        // Not in a first update (a made or retargeted table opens at the bottom at once) nor a warm agent's catch-up.
        if hasUpdated, !hasFilled, input.followRequest != lastFollowRequest { sentBeforeFill = true }
        commitSlides = hasUpdated && (hasFilled || sentBeforeFill) && !input.catchesUp
        isCatchingUp = input.catchesUp
        defer { commitSlides = false }
        if !hasUpdated {
            resumed = resume(input)
        } else if input.memory !== memory {
            input.memory?.holder = self  // the same agent's new state object: this table keeps into it
        }
        memory = input.memory
        if !input.rows.isEmpty { switchWatch.mark(.transcriptFill) }
        // Before anything below queues a run-loop block: the switch ends ahead of them (#785).
        let endsSwitch = switchWatch.firstRows(!input.rows.isEmpty)
        if endsSwitch, let scrollView { switchWatch.endWithCommit(of: scrollView) }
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
        taskKeys = input.taskKeys
        diffOpener = input.diffOpener
        providerInfo = input.providerInfo
        if input.linkPreviewer !== linkPreviewer { linkPreviewer?.hover.hover(nil, by: self) }  // its bubble: not ours now
        linkPreviewer = input.linkPreviewer
        transcriptAttachments = input.transcriptAttachments
        transcriptFiles = input.transcriptFiles
        messageActionContext = input.messageActionContext
        isLoadingOlder = input.isLoadingOlder
        layoutSource = input.transcriptLayouts
        rows = input.rows

        let leading = input.showsLoadEarlier && input.loadOlder != nil ? 1 : 0
        pendingQuestions.host = input.pendingQuestionHost  // before the rows: a cell made for them shows it
        let diff = applyRows(input.rows, leading: leading, replacing: retargets, resuming: resumed)
        updatePendingQuestions()
        if !hasFilled { hasFilled = TranscriptScroller.hasContent(items) }
        if loadEarlierFinished {
            // The page has landed (this update or the one that prepended it): the anchor waits for nothing else.
            loadEarlierFinished = false
            loadEarlierAnchor = nil
        }
        // A full replace reloaded every cell with this context already: only the chrome is left to tell.
        if contextChanged, diff.isFullReplace { chromeContextChanged() } else if contextChanged { refreshCells() }
        requestLayoutsIfStale()
        if jump { jumpToLatest() } else if follow && diff.isEmpty { scrollToBottom(animated: false) }
        publishPin()
        scheduleChromeRefresh()
        if endsSwitch { switchWatch.endAfterCommit() }
    }

    /// The table is shown another agent (ADR 0016, #793): it starts over as a new one would, in the update that calls
    /// this. The previous agent's position, pin, expanded rows and request baselines go to its memory first (`keepInMemory`,
    /// #795); then nothing of it stays here (row state, selection, hover, what its rows drew) or is still to come
    /// (`agentEpoch`: its landings, Load earlier, height animations), and the update resumes the new agent where it was
    /// left (`resume`). The agent's store keeps its layouts. New per-agent state of the coordinator is kept in the
    /// memory or cleared here.
    private func retarget() {
        keepInMemory()
        agentEpoch += 1
        switchWatch = SessionSwitchWatch(probe: switchWatch.probe)
        switchWatch.mark(.transcriptMake)
        pendingHeightChanges.removeAll()
        expansions.removeAll()
        layouts.drawn.removeAll()
        layouts.pendingLandings.removeAll()
        endScrollAnimation()  // nothing waits for it now
        stopFollow()
        bottomPadding.clear()
        // A scroll the person has under way is the scroll view's, not the agent's.
        let userScrolling = scroller.pin.userScrolling
        scroller = TranscriptScroller()
        scroller.pin.userScrolling = userScrolling
        hasUpdated = false
        hasFilled = false
        sentBeforeFill = false
        quietRows.removeAll()
        loadEarlierAnchor = nil
        loadEarlierFinished = false
        needsFullHeightNote = false
        for cell in pendingQuestions.cells.values { cell.removeFromSuperview() }
        pendingQuestions.cells.removeAll()
        rowState.reset()
        textSelection.select(nil)
        resetChrome()
        geometryRetargeted()
    }

    /// The table leaves the shown agent (another agent, the table goes away, or another table takes its memory): the
    /// memory takes where it was left. Only while this table holds it: one made for the agent since (a moved tab, made
    /// before this one is dismantled) has the memory from then on.
    func keepInMemory() {
        guard hasUpdated, let memory, memory.holder === self else { return }
        memory.kept = TranscriptScroller.kept(currentAnchor())
        memory.rows = rowState.snapshot()
        memory.followRequest = lastFollowRequest
        memory.jumpRequest = lastJumpRequest
        memory.holder = nil
    }

    /// The table shows an agent (first update since a retarget or since it was made): its expanded rows before any is
    /// laid out, and the anchor to restore (`TranscriptScroller.resuming`; nil: the bottom) for this update's commit, so
    /// the first frame showing the agent shows where it was left. Another table still holding the memory keeps into it
    /// first.
    private func resume(_ input: Input) -> TranscriptScroller.Anchor? {
        guard let memory = input.memory else { return nil }
        if let holder = memory.holder, holder !== self { holder.keepInMemory() }
        memory.holder = self
        let ids = memory.rows.isEmpty ? nil : TranscriptRowState.ids(in: input.rows)
        if let ids { rowState.restore(memory.rows, keeping: ids) }
        let requested = input.followRequest != memory.followRequest || input.jumpRequest != memory.jumpRequest
        let rows = input.rows
        let showsLoadEarlier = input.showsLoadEarlier && input.loadOlder != nil
        let anchor = TranscriptScroller.resuming(memory.kept, requested: requested) { id in
            id == TranscriptItem.bottomID || (id == TranscriptItem.loadEarlierID && showsLoadEarlier)
                || (ids?.contains(id) ?? rows.reversed().contains { $0.id == id })
        }
        if anchor != nil { scroller.release() }
        return anchor
    }

    /// Brings the items in line with `rows`: nothing for the rows applied last, their hint's rows when they follow them (#628), else every item compared.
    /// `replacing` (a retarget): every item replaced, whatever ids the rows share with the last ones.
    /// `resuming`: the anchor the commit restores instead of the current one (the agent shown again where it was left).
    private func applyRows(_ rows: TranscriptRows, leading: Int, replacing: Bool, resuming: TranscriptScroller.Anchor?) -> TranscriptItemDiff {
        defer { (appliedGeneration, appliedLeading) = (tableView == nil ? 0 : rows.generation, leading) }
        if replacing {
            // Another agent's rows: none is the row it shares an id with.
            let newItems = TranscriptItem.items(rows: rows, showsLoadEarlier: leading == 1)
            let diff = TranscriptItemDiff.fullReplace(items, newItems)
            commit(diff, keepingRowViews: heightAnimationsRunning == 0, resuming: resuming) { store.replace(with: newItems) }
            return diff
        }
        let follows = rows.generation != 0 && leading == appliedLeading && tableView != nil
        if follows, rows.generation == appliedGeneration { return TranscriptItemDiff() }
        if follows, rows.changes?.previous == appliedGeneration,
           let patch = TranscriptItemDiff.following(items, rows: rows, leading: leading, indexOf: { indexByID[$0] }) {
            counters.itemsCompared += patch.compared
            if !patch.diff.isEmpty { commit(patch.diff, resuming: resuming) { store.apply(patch) } }
            return patch.diff
        }
        let newItems = TranscriptItem.items(rows: rows, showsLoadEarlier: leading == 1)
        let diff = TranscriptItemDiff.between(items, newItems)
        counters.itemsCompared += newItems.count
        if !diff.isEmpty { commit(diff, resuming: resuming) { store.replace(with: newItems) } }
        return diff
    }

    /// Makes the change to the items (`change`) and updates the table, keeping the reading position.
    /// `keepingRowViews` (a retarget's full replace, #816): the shown row views take the new rows instead of a reload.
    private func commit(
        _ diff: TranscriptItemDiff, keepingRowViews: Bool = false, resuming: TranscriptScroller.Anchor? = nil,
        change: () -> TranscriptItemStore.Previous
    ) {
        guard let tableView else { return }
        let current = currentAnchor()
        isAdjusting = true
        let oldCount = items.count
        let previous = change()
        let anchor = loadEarlierAnchorIfPrepending(diff) ?? resuming ?? current
        enteringLive.formIntersection(indexByID.keys)
        quietRows.formIntersection(indexByID.keys)
        if commitSlides, !diff.isFullReplace, animatesText, scroller.pin.isPinned {
            for index in diff.inserted where items.indices.contains(index) { enteringLive.insert(items[index].id) }
        } else if isCatchingUp, !diff.isFullReplace {
            for index in diff.inserted.union(diff.reloaded) where items.indices.contains(index) { quietRows.insert(items[index].id) }
        }
        if diff.isFullReplace || !diff.removed.isEmpty {
            let ids = Set(indexByID.keys)
            pruneLayouts(keeping: ids)
            rowState.prune(keeping: TranscriptRowState.ids(in: rows))
        }
        // Before the table asks for heights: rows the store has laid out show drawn at once (a warm agent: every row).
        requestLayouts(diff.isFullReplace ? nil : diff.inserted.union(diff.reloaded))
        withoutAnimation {
            if diff.isFullReplace, keepingRowViews {
                replaceKeepingRowViews(tableView, oldCount: oldCount)
            } else if diff.isFullReplace {
                counters.fullReloads += 1
                tableView.reloadData()
            } else {
                tableView.beginUpdates()
                if !diff.removed.isEmpty { tableView.removeRows(at: Self.tableRows(diff.removed), withAnimation: []) }
                if !diff.inserted.isEmpty { tableView.insertRows(at: Self.tableRows(diff.inserted), withAnimation: []) }
                tableView.endUpdates()
                if !diff.reloaded.isEmpty {
                    // In place: drawn rows keep their last layout until the new one lands.
                    refreshDrawnCells(Self.tableRows(diff.reloaded))
                    tableView.noteHeightOfRows(withIndexesChanged: Self.tableRows(diff.reloaded))
                }
            }
        }
        noteGeometryCommit(diff, keepingRowViews: keepingRowViews)
        fitDocument()
        // Rows added or changed in place slide into view while pinned; a full replace (first fill, retarget) snaps.
        restore(anchor, eligible: previous.existed, slides: commitSlides && !diff.isFullReplace)
        isAdjusting = false
        observeGeometry()
    }

    /// Every item replaced without `reloadData` (#816: it frees every row view and cell, and the table makes them again).
    /// The new items line up with the old ones from the bottom (a retarget ends there): the old ones above them go, or
    /// the new ones above them come, in one update; the rest keep their row views and show their new rows.
    private func replaceKeepingRowViews(_ tableView: NSTableView, oldCount: Int) {
        let newCount = items.count
        tableView.beginUpdates()
        if oldCount > newCount { tableView.removeRows(at: Self.tableRows(IndexSet(integersIn: 0 ..< oldCount - newCount)), withAnimation: []) }
        if newCount > oldCount { tableView.insertRows(at: Self.tableRows(IndexSet(integersIn: 0 ..< newCount - oldCount)), withAnimation: []) }
        tableView.endUpdates()
        let kept = Self.tableRows(IndexSet(integersIn: newCount - min(oldCount, newCount) ..< newCount))
        guard !kept.isEmpty else { return }
        reshow(kept, in: tableView)
        tableView.noteHeightOfRows(withIndexesChanged: kept)
    }

    /// The shown views of `tableRows` take their (new) items: a drawn cell its row, Load earlier its state; a view of
    /// the wrong kind (a placeholder for a laid-out row, Load earlier for a row, anything but its own cell for the
    /// hosted row) is replaced. The bottom lines up with the bottom: no view either side.
    private func reshow(_ tableRows: IndexSet, in tableView: NSTableView) {
        var replace = IndexSet()
        tableView.enumerateAvailableRowViews { rowView, row in
            guard tableRows.contains(row) else { return }
            let view = rowView.view(atColumn: 0)
            switch items[row - 1] {
            case .bottom: break
            case .loadEarlier:
                if let cell = view as? TranscriptLoadEarlierCell {
                    configure(cell)
                } else {
                    replace.insert(row)
                }
            case .row:
                switch kind(ofItem: row - 1) {
                case .drawn(let layout), .waiting(.some(let layout)):
                    if let cell = view as? TranscriptDrawnCell {
                        prepare(cell, layout, id: items[row - 1].id)
                    } else {
                        replace.insert(row)
                    }
                case .waiting(.none):
                    if view is TranscriptPlaceholderCell {
                        counters.placeholders += 1
                    } else {
                        replace.insert(row)
                    }
                case .hosted(let pending):
                    if (view as? NSView) !== pendingQuestionCell(pending) { replace.insert(row) }
                }
            }
        }
        if !replace.isEmpty { tableView.reloadData(forRowIndexes: replace, columnIndexes: IndexSet(integer: 0)) }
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
        if row == 0 { return Self.edgeInset + obscuredTop }
        guard row <= items.count else { return Self.edgeInset }
        return height(ofItem: row - 1)
    }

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

    // MARK: Heights

    func height(ofItem index: Int) -> Double {
        switch items[index] {
        case .bottom: return Self.edgeInset + bottomPadding.height
        case .loadEarlier: return TranscriptLoadEarlierCell.height
        case .row: break
        }
        switch kind(ofItem: index) {
        case .hosted(let pending): return pendingQuestionHeight(pending)
        case .drawn(let layout), .waiting(.some(let layout)): return layout.height(expansion(of: layout))
        case .waiting(.none): return TranscriptColumn.placeholderHeight
        }
    }

    // MARK: Cells

    /// The Load earlier row's cell (reused, else made), showing whether a page loads.
    private func loadEarlierCell(_ tableView: NSTableView) -> TranscriptLoadEarlierCell {
        let cell = tableView.makeView(withIdentifier: TranscriptLoadEarlierCell.reuseIdentifier, owner: nil)
            as? TranscriptLoadEarlierCell ?? TranscriptLoadEarlierCell(frame: .zero)
        configure(cell)
        return cell
    }

    private func configure(_ cell: TranscriptLoadEarlierCell) {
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

    /// How far the scroll view runs under a top bar (#886): the top spacer grows by it and the scroller starts below
    /// it, so the first row opens clear of the bar and scrolls under it.
    private(set) var obscuredTop = 0.0

    func setObscuredTop(_ inset: Double) {
        let inset = max(0, inset.rounded())
        guard inset != obscuredTop else { return }
        obscuredTop = inset
        scrollView?.scrollerInsets.top = inset
        // Before the first update the table has no rows laid out yet: its first pass reads the new height.
        if hasUpdated { changeHeights(IndexSet(integer: 0)) }
    }

    var visibleTop: Double { Double(scrollView?.contentView.bounds.minY ?? 0) }

    private func top(ofItem index: Int) -> Double { Double(tableView?.rect(ofRow: index + 1).minY ?? 0) }

    /// The first visible item now, unless pinned (then nil: keep the bottom).
    func currentAnchor() -> TranscriptScroller.Anchor? {
        guard !scroller.pin.isPinned, let tableView, !items.isEmpty else { return nil }
        let row = tableView.row(at: NSPoint(x: 0, y: visibleTop))
        let index = row < 1 ? (row == 0 ? 0 : items.count - 1) : min(row - 1, items.count - 1)
        return scroller.anchor(visibleTop: visibleTop, itemTops: [(items[index].id, top(ofItem: index))])
    }

    /// Scrolls so the anchor keeps its place (or to the bottom without one). `eligible` limits which rows may stand in
    /// for an anchor row that is gone. `slides`: landed content, so a pinned view slides to the bottom (#233);
    /// anything else that keeps the bottom snaps there (and ends a slide). Under the task card landings snap
    /// (`TranscriptScroller.landingsSlide`); `revealing` (the card unfolded) slides anyway.
    func restore(_ anchor: TranscriptScroller.Anchor?, eligible: ((String) -> Bool)?, slides: Bool = false, revealing: Bool = false) {
        guard let tableView, let scrollView else { return }
        let slides = revealing || (slides && TranscriptScroller.landingsSlide(lastRow: rows.last))
        // Jump to latest is on its way to the bottom and tracks it each step: jumping there now would jitter.
        if isAnimatingScroll && anchor == nil { return }
        if anchor == nil, holdAtReply() { return }
        if anchor == nil, scroller.pin.isPinned, slides || followIsLive(), slideToBottom() { return }
        stopFollow()
        var tops: [(id: String, top: Double)] = []
        var members: [String: [String]] = [:]
        if let anchor {
            if let index = indexByID[anchor.id] {
                tops = [(anchor.id, top(ofItem: index))]
            } else {
                members = TranscriptScroller.groups(in: items, holdingCallOf: anchor.id)
                for (index, item) in items.enumerated() where eligible?(item.id) ?? true || members[item.id] != nil { tops.append((item.id, top(ofItem: index))) }
            }
        }
        let offset = scroller.offset(
            restoring: anchor, itemTops: tops, members: members, contentHeight: Double(tableView.frame.height),
            viewportHeight: Double(scrollView.contentView.bounds.height)
        )
        scroll(to: offset)
    }

    func scroll(to offset: Double) {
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

    var bottomOffset: Double {
        guard let tableView, let scrollView else { return 0 }
        return max(0, Double(tableView.frame.height - scrollView.contentView.bounds.height))
    }

    func scrollToBottom(animated: Bool) {
        guard let scrollView else { return }
        stopFollow()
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
        // Height changes that arrived while it animated.
        runHeightPass()
    }

    /// Stops a Jump to latest. Height changes that waited for it get their pass however it ended (finished, cut short by
    /// a plain scroll to the bottom, or by the person scrolling).
    func endScrollAnimation() {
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
        // A slide trailing the bottom (#233) is following: the pin sees its target.
        let offset = bottomFollow.pinOffset(visibleTop)
        return TranscriptPin.Geometry(
            offset: offset, contentHeight: Double(tableView?.frame.height ?? 0),
            containerHeight: Double(scrollView?.contentView.bounds.height ?? 0)
        )
    }

    /// Records the geometry our own change left (no follow: we just placed it).
    func observeGeometry() {
        shrinkBottomPadding()
        _ = scroller.observe(geometry())
        publishPin()
    }

    /// The bottom without the padding (#913).
    var realBottomOffset: Double {
        guard let tableView, let scrollView else { return 0 }
        return max(0, Double(tableView.frame.height - scrollView.contentView.bounds.height) - bottomPadding.height)
    }

    /// Keeps only the padding the view's position still needs (it only shrinks).
    func shrinkBottomPadding() {
        guard bottomPadding.isActive else { return }
        if bottomPadding.observe(offset: visibleTop, realMax: realBottomOffset) { applyBottomPadding() }
    }

    /// Tells the table the spacer's height changed.
    func applyBottomPadding() {
        guard let tableView, tableView.numberOfRows > 0 else { return }
        let wasAdjusting = isAdjusting
        isAdjusting = true
        withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: tableView.numberOfRows - 1)) }
        fitDocument()
        isAdjusting = wasAdjusting
    }

    /// Unpinned by the table itself (a tall reply, #856), the pill told.
    func stopFollowing() { scroller.stopFollowing(); publishPin() }

    /// The newest row that counts for the pill's "N new" (#850).
    private func lastCountedRowID() -> String? {
        for item in items.reversed() {
            if case .row(let row) = item, JumpPillState.counts(row) { return row.id }
        }
        return nil
    }

    private func publishPin() {
        let pinned = scroller.pin.isPinned
        publishedPinned = pinned
        // Following (the hot path: every scroll tick and streamed chunk) with nothing to tell.
        if pinned && !publishedPill.isAway { return }
        let geometry = geometry()
        let next = JumpPillState.next(
            publishedPill, isPinned: pinned, distance: max(0, geometry.contentHeight - geometry.offset - geometry.containerHeight),
            lastRowID: lastCountedRowID()
        )
        guard next != publishedPill else { return }
        publishedPill = next
        onNextTurn { coordinator in
            guard let binding = coordinator.jumpPill, binding.wrappedValue != next else { return }
            withAnimation(Motion.toggle(reduceMotion: coordinator.reduceMotion)) { binding.wrappedValue = next }
        }
    }

    @objc private func boundsDidChange(_ notification: Notification) {
        // Every scroll, ours too: other rows in view (their strips), other rows under a still pointer.
        scheduleChromeRefresh()
        guard !isAdjusting else { return }
        shrinkBottomPadding()
        let follow = scroller.observe(geometry())
        publishPin()
        // The person scrolled away mid-slide: it stops where they took it.
        if !scroller.pin.isPinned { stopFollow() }
        // An animated scroll (Jump to latest) is already on its way down; following would cut it short. A slide never
        // asks (the pin sees its target).
        guard !isAnimatingScroll else { return }
        if follow, !holdAtReply() { scrollToBottom(animated: false) }
    }

    @objc private func frameDidChange(_ notification: Notification) {
        viewportHeightChanged()
        scheduleChromeRefresh()
        // A width change lays rows out at the new column: at most one pass per turn while a live resize sends a frame
        // change per step.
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
    }

    /// The width changed: rows take their layouts at the new column (each keeps the one it drew until its own lands) and
    /// the anchor (or the bottom) keeps its place.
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
        noteGeometryChange("width \(width) \(rows.count) rows")
        withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: rows) }
        fitDocument()
        restore(anchor, eligible: nil)
        isAdjusting = false
        if !isInLiveResize && layouts.requestedPartially { layouts.requestedContext = nil }  // the rows the resize steps skipped
        requestLayoutsIfStale()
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
        return Task { [weak self, epoch = agentEpoch] in
            // Nothing prepended (failure, stale page, cancellation): leave the scroll position alone.
            let loaded = await loadOlder()
            // Another agent's table since: the anchor there is not this load's.
            guard let self, self.agentEpoch == epoch else { return }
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
}
#endif
