import Foundation
import PercolatorProtocol
import SwiftUI

/// The transcript host's state and decisions, without a view (#983): what both apps' transcripts share. It holds the
/// items, their layouts, the pin and reading position, the follow slide, expansions, padding and counters, and decides
/// what each update, landing, toggle and scroll does; its view (`TranscriptViewport`: the Mac table, the iOS collection
/// view) only measures and moves. One per host view, across agents (ADR 0016: a retarget starts it over).
///
/// Ordering contract: landings and height changes collect and apply on the next run-loop turn (`perform(nextTurn:)`),
/// together, never inside an update; the landing pass ends in one `changeHeights` (pin or anchor kept).
@MainActor final class TranscriptHostCore: TranscriptMemoryHolder {
    /// The bottom spacer's own height, under `obscuredBottom` and the padding: never 0 (a table row can't be).
    static let endSpacer = 1.0
    /// Jump to latest's duration.
    static let jumpDuration = 0.25
    /// How long an expansion waits for its row's height to change before that change no longer animates.
    static let expansionWindow = 1.0

    weak var viewport: (any TranscriptViewport)?

    // MARK: Motion

    /// Reduce Motion as the environment says, and a test's override.
    var environmentReducesMotion = false
    var reduceMotionOverride: Bool?
    var reduceMotion: Bool { reduceMotionOverride ?? environmentReducesMotion }
    /// Text arriving animates (`EnvironmentValues.textMotion`, #233): off under `-UITesting`.
    var textMotion = true
    /// Streamed chunks fade in and the pinned view slides to follow (`Motion.animatesText`).
    var animatesText: Bool { Motion.animatesText(reduceMotion: reduceMotion, textMotion: textMotion) }

    // MARK: Items

    var store = TranscriptItemStore()
    var items: [TranscriptItem] { store.items }
    var versions: [Int] { store.versions }
    var indexByID: [String: Int] { store.indexByID }
    var rows = TranscriptRows()
    /// The generation of the rows applied last and whether Load earlier led them: the next rows' change hint applies
    /// only on top of exactly those (#628).
    var appliedGeneration = 0, appliedLeading = 0

    // MARK: Layouts

    /// The agent's layouts (ADR 0014); nil: `ownLayoutStore`.
    var layoutSource: TranscriptLayoutSource?
    /// Used without a source: `init`'s (tests: one laying out nothing keeps rows waiting), else its own.
    private(set) lazy var ownLayoutStore = givenLayoutStore ?? TranscriptLayoutStore()
    private let givenLayoutStore: TranscriptLayoutStore?
    /// What rows showed and asked for (`TranscriptHostCore+Layouts`).
    var layouts = LayoutState()
    /// What the layout context takes from the surface: file links, the provider's cost, the diff root.
    var linksFiles = false
    var providerInfo: ProviderInfo?
    var diffRoot: String?
    /// The prose body size rows lay out at (#984: iOS follows Dynamic Type; a change lays rows out again, the store keeps
    /// the old context's layouts per its LRU).
    var bodySize = TranscriptType.defaultBodySize

    // MARK: Position

    var scroller = TranscriptScroller()
    let rowState = TranscriptRowState()
    /// Each turn's work folded under its prompt (#1508), opened and closed in `rowState`.
    private let turnFolds = TurnFoldInsertion()
    /// A turn fold opened or closed, or a gallery image picked: the host updates again with its last input, so the rows fold again.
    var onTurnFoldToggle: (() -> Void)?
    /// True while that update runs: the view plays its change (`TranscriptFoldSlide`).
    var isTogglingFold = false
    /// Ends the slide under way should its animation never complete (`runFoldSlide`), and its clock (tests).
    var foldSlideEnd: Task<Void, Never>?
    var foldSlideClock: any Clock<Duration> = ContinuousClock()
    /// True while a gallery's pick updates (#1522): the changed row is laid out before it shows.
    var isPickingImage = false
    /// How long main waits at most for an opening fold's rows to lay out.
    var foldBudget = Duration.milliseconds(80)
    /// The rows before folding (nil: the host doesn't fold): rows a closed fold hides keep their state and can be revealed.
    private(set) var unfoldedRows: TranscriptRows?

    /// The ids whose row state stays: the shown rows' and those a closed turn fold hides.
    func keptIDs(_ rows: some Sequence<TranscriptRow>) -> Set<String> {
        TranscriptRowState.ids(in: rows).union(unfoldedRows.map { TranscriptRowState.ids(in: $0) } ?? [])
    }
    var hasUpdated = false
    /// Content rows shown (not only the activity line; a new session's first prompt under it isn't a send), or a send
    /// from this surface (a follow request) before them: until then nothing enters live.
    var hasFilled = false, sentBeforeFill = false
    /// The requests of the last update (readable: tests check a request reached the table).
    private(set) var lastFollowRequest = 0
    private(set) var lastJumpRequest = 0
    private var lastTurnActive = false
    private var lastPromptID: String?
    /// The shown agent's memory (#795): written when the host leaves the agent (`keepInMemory`).
    private(set) var memory: TranscriptMemory?
    /// Set by Load earlier: the row that was first keeps the top once older rows land above it.
    var loadEarlierAnchor: TranscriptScroller.Anchor?
    /// Load earlier was pressed at the bottom: pages that show nothing new (their rows fold) leave the view there (#1610).
    var loadEarlierFromBottom = false
    /// The row a landed page left below the viewport top (#1610): the anchor until the person scrolls or toggles a row, so
    /// the page's rows above it grow upward, out of view, as their layouts land.
    var landedRowID: String?
    /// The row of the latest landing's card when it offers Archive Session (#1632); nil: none, or that work came back.
    private(set) var archivableLanding: String?
    /// `firstUnfoldedCall` when the load began.
    private var loadEarlierFirstCall: String?
    /// The turn the unfolded rows start inside (`foldTurns`).
    private(set) var cutTurn: CutTurn?
    /// The load returned true: the next update is the last that may use `loadEarlierAnchor`.
    var loadEarlierFinished = false
    /// The older-page load the host offers (its Load earlier row's), and whether the session pages already (a jump).
    var loadOlder: (@MainActor @Sendable () async -> Bool)?
    var isLoadingOlder = false
    /// Fetches tool results the window left out (#1704); asked for those the shown rows need (`requestLeftOutResults`).
    var loadToolResults: LeftOutResults.Loader?
    /// The generation of the rows last searched for left-out results: the next output is searched where it changed.
    private var searchedGeneration = 0
    /// The Load earlier under way (#1531: one at a time).
    private(set) var loadEarlierTask: Task<Void, Never>?
    /// A load failed: scrolling loads no more until Load earlier is pressed (or another agent shows).
    private(set) var autoLoadPaused = false
    /// Loads a landing page ran without the person scrolling since (`maxChainedLoads`).
    var chainedLoads = 0
    /// A landed page checks whether the view is still near the top, once its rows are in.
    var checksNearTopOnLanding = false
    /// How near the top (in viewport heights) the person's scroll loads the older page.
    static let autoLoadDistance = 1.5
    /// Pages loaded one after another while the view stays near the top, before the person scrolls again.
    static let maxChainedLoads = 4
    /// Pages a transcript shorter than its view loaded by itself since the agent was shown (#1704, `maxFillLoads`).
    var fillLoads = 0
    static let maxFillLoads = 4
    /// The load under way is a fill's: the view stays at the bottom while it is pinned.
    private var isFilling = false
    /// A fill's load failed: no more until the conversation is followed anew. Never `autoLoadPaused`: nobody asked for
    /// the fill, so the person's scroll still loads.
    private var fillPaused = false
    /// The host's rows are a whole conversation, followed live (`transcriptFillsView`). Turning on (a first snapshot, a
    /// reconnect's) starts the fill over.
    var fillsShortViews = true {
        didSet {
            guard fillsShortViews, !oldValue else { return }
            (fillLoads, fillPaused) = (0, false)
        }
    }
    /// How far past the top (points) the person's bounce pulls the view to load the older page (#1704).
    static let pullDistance = 8.0
    /// Our own scrolling and height changes: offset changes they cause are not the person's.
    var isAdjusting = false
    var isAnimatingScroll = false
    var scrollAnimation: Timer?
    /// The row a jump put at the top: it stays there through landings and height changes until the person scrolls or
    /// the view follows again.
    var revealedRowID: String?
    /// The call within that row (a group) the view is kept at.
    var revealedCallID: String?
    /// The row the jump flash covers now (#871, #1085: timed here, drawn by the viewport), its timer and clock (tests).
    var highlightedRowID: String?
    var highlightRemoval: Task<Void, Never>?
    var highlightClock: any Clock<Duration> = ContinuousClock()
    /// How long a resize step waits for the rows in view to lay out (`layOutInView`): what's left of a frame once the
    /// step's own layout and draw are counted (tests: longer, a loaded machine misses it).
    var resizeStepBudget = Duration.milliseconds(8)
    /// The update under way may slide a pinned view to rows it adds (#233): not a first update.
    var commitSlides = false
    /// The reply a follow may stop at (#856): the newest one added or changed live since the last width change.
    var holdableReply: String?
    /// Who the memory sees holding it (`TranscriptMemory.holder`): the host view when it sets itself (the Mac table,
    /// which forwards `keepInMemory` here), else the core.
    weak var memoryHolderOverride: (any TranscriptMemoryHolder)?
    var memoryHolder: any TranscriptMemoryHolder { memoryHolderOverride ?? self }
    /// Ids of rows inserted live into a following table, until their cell takes them (#856: a reply sweeps in, a sent
    /// prompt springs in). Loaded history, a retarget's rows and rows added to a reading position never enter.
    var enteringLive: Set<String> = []
    /// The update's prompt landed where its `.sending` row was drawn (`PromptSpring.landsSent`): it already sprang in,
    /// so `rowsApplied` takes it out of `enteringLive`.
    private var landedSentPrompt: String?
    /// Ids of rows a catch-up (`catchesUp`) added or changed, until their current layout shows: drawn as laid out, never
    /// fading in from what the cell showed before.
    var quietRows: Set<String> = []
    /// The last update was a catch-up: until the next one, landings snap and a follow never stops at a tall reply.
    private(set) var isCatchingUp = false
    /// The pinned view sliding to a new bottom (#233, `TranscriptHostCore+Follow`), and its clock (tests).
    var bottomFollow = ScrollFollow()
    var followClock: any Clock<Duration> = ContinuousClock() {
        didSet { followNow = MotionTime.elapsed(on: followClock) }
    }
    var followNow: () -> Duration = MotionTime.elapsed(on: ContinuousClock())
    /// The bottom spacer's transient extra height after a collapse while pinned (#913): only shrinks, see
    /// `TranscriptBottomPadding`. Cleared by `retarget`.
    var bottomPadding = TranscriptBottomPadding()
    /// How far the view runs under a top bar (#886): the top inset grows by it.
    var obscuredTop = 0.0
    /// How far the composer (and the banners stacked with it) covers the view's bottom (#1105): the bottom spacer grows
    /// by it, so the last row rests above the bubble and everything measuring the bottom sees it.
    var obscuredBottom = 0.0
    var publishedPinned = true
    /// What the pill was last told (#850), and where it is told.
    var publishedPill = JumpPillState.Mirror()
    var jumpPill: Binding<JumpPillState.Mirror>?
    var lastViewportHeight = 0.0
    /// The heights a viewport resize re-pinned at this turn (#1106), and whether one waits for the next turn.
    var resizeRepinHeights: Set<Double> = []
    var resizeRepinDeferred = false

    // MARK: Heights

    var pendingHeightChanges = Set<String>()
    /// Rows whose expansion changed, and when: the height pass that moves their height animates it.
    var expansions: [String: Date] = [:]
    var heightPassScheduled = false
    /// Animated height changes not yet ended, whichever agent started them: the view settles their rows' geometry at
    /// the end, so a retarget meanwhile reloads (#816).
    var heightAnimationsRunning = 0

    /// Bumped by each retarget: work begun for an earlier agent (a landing, a Load earlier, a height animation) checks
    /// it and does nothing.
    private(set) var agentEpoch = 0

    /// Package tests only: what the host did (a count that keeps rising while nothing changes is a feedback loop).
    var counters = Counters()

    init(layoutStore: TranscriptLayoutStore? = nil) {
        givenLayoutStore = layoutStore
        rowState.onChange = { [weak self] id in self?.rowStateChanged(id) }
    }

    /// The host goes away: its slide and Jump to latest end, its row state tells nobody.
    func close() {
        keepInMemory()
        endScrollAnimation()
        stopFollow()
        clearHighlight()
        endFoldSlide()
        rowState.onChange = nil
    }

    // MARK: Updates

    /// What an update of the host's rows says (the surface's input, its view-free part).
    struct Update {
        var rows: TranscriptRows
        var isTurnActive = false
        var followRequest = 0
        var jumpRequest = 0
        var memory: TranscriptMemory?
        /// The rows catch up on what a warm agent got while no view showed it (#637): shown as a first fill would.
        var catchesUp = false
        /// Load earlier leads the rows (shown, and a load to run).
        var showsLoadEarlier = false
        /// A row to scroll to and highlight, once its rows hold it.
        var reveal: TranscriptReveal?
    }

    /// The first part of an update: where a resumed agent was left, and whether the update follows or jumps.
    struct Begun {
        var resumed: TranscriptScroller.Anchor?
        var follow = false
        var jump = false
        var reveal: TranscriptReveal?
    }

    /// The surface's rows with each turn folded as `rowState` says (`TurnFolding`): what the host shows. Called before
    /// `begin` and again after it (a resumed agent's folds open only then).
    func foldTurns(_ rows: TranscriptRows, isTurnActive: Bool, folds: Bool = true, turnStartedAt: Date? = nil,
                   cut: CutTurn? = nil) -> TranscriptRows {
        unfoldedRows = folds ? rows : nil
        cutTurn = folds ? TurnFolding.cut(cut, heading: rows) : nil
        guard folds else { return rows }
        return turnFolds.rows(rows, isExpanded: { [rowState] in rowState.isExpanded($0, default: false) }, isTurnActive: isTurnActive,
                              turnStartedAt: turnStartedAt, cut: cut)
    }

    /// An update's decisions before its rows apply. A retarget (another agent) runs first (`retarget`).
    func begin(_ update: Update) -> Begun {
        var begun = Begun()
        begun.reveal = update.reveal
        // Not in a first update (a made or retargeted table opens at the bottom at once) nor a warm agent's catch-up.
        if hasUpdated, !hasFilled, update.followRequest != lastFollowRequest { sentBeforeFill = true }
        commitSlides = hasUpdated && (hasFilled || sentBeforeFill) && !update.catchesUp
        isCatchingUp = update.catchesUp
        if !hasUpdated {
            begun.resumed = resume(update)
        } else if update.memory !== memory {
            update.memory?.holder = memoryHolder  // the same agent's new state object: this host keeps into it
        }
        memory = update.memory
        // Not a message the running turn read (#1512): it was followed when sent, and may land while the person reads above.
        let promptID = update.rows.last(where: \.startsTurn)?.id
        landedSentPrompt = PromptSpring.landsSent(from: rows, to: update.rows) ? promptID : nil
        if hasUpdated {
            begun.follow = update.followRequest != lastFollowRequest || (update.isTurnActive && !lastTurnActive)
                || isNewPrompt(promptID, in: update.rows)
            begun.jump = update.jumpRequest != lastJumpRequest
        }
        hasUpdated = true
        lastFollowRequest = update.followRequest
        lastJumpRequest = update.jumpRequest
        lastTurnActive = update.isTurnActive
        lastPromptID = promptID
        if begun.follow || begun.jump {
            scroller.follow()
            loadEarlierAnchor = nil
            landedRowID = nil
            revealedRowID = nil
        }
        return begun
    }

    /// `promptID` (the update's newest prompt) is another than the last one's and came after the rows shown before: one
    /// an older page brought in (Load earlier, #1531) lies above them, history the view must not follow to the bottom for.
    /// The rows that were first may be folded under that prompt now: a prompt while none was shown and a page is landing
    /// (its anchor still waits) is the page's.
    private func isNewPrompt(_ promptID: String?, in newRows: TranscriptRows) -> Bool {
        guard let promptID, promptID != lastPromptID else { return false }
        if let shownFirst = rows.first?.id, shownFirst != promptID,
           let shownIndex = newRows.firstIndex(where: { $0.id == shownFirst }),
           let promptIndex = newRows.lastIndex(where: { $0.id == promptID }) {
            return promptIndex > shownIndex
        }
        return !(lastPromptID == nil && loadEarlierAnchor != nil)
    }

    /// After the rows applied: what the update learned of them.
    func rowsApplied() {
        if let landedSentPrompt { enteringLive.remove(landedSentPrompt) }
        landedSentPrompt = nil
        if !hasFilled { hasFilled = TranscriptScroller.hasContent(items) }
        if loadEarlierFinished { // The page has landed (this update or the prepending one): the anchor waits no more.
            loadEarlierFinished = false
            loadEarlierAnchor = nil
        }
        if checksNearTopOnLanding {
            checksNearTopOnLanding = false
            onNextTurn { core in core.earlierLanded() }
        }
    }

    /// The update's end: a jump or follow it asked for, the pin told.
    func finish(_ begun: Begun, diff: TranscriptItemDiff) {
        if begun.jump { jumpToLatest() } else if begun.follow && diff.isEmpty { scrollToBottom(animated: false) }
        if let reveal = begun.reveal, !reveal.isDone { show(reveal) }
        publishPin()
        commitSlides = false
        requestLeftOutResults()
        fillIfShort()
    }

    /// Asks for the left-out results the shown rows need (#1704): of the rows that changed since the last search, or of
    /// all when that isn't known. The session skips those under way.
    private func requestLeftOutResults() {
        guard let loadToolResults, rows.generation == 0 || rows.generation != searchedGeneration else { return }
        let ids: [String]
        if rows.generation != 0, let changes = rows.changes, changes.previous == searchedGeneration {
            let first = min(changes.stablePrefix, rows.count)
            ids = leftOutResults(in: changes.changed.filteredIndexSet { $0 < first }.map { rows[$0] }) + leftOutResults(in: rows[first...])
        } else {
            ids = leftOutResults(in: rows)
        }
        searchedGeneration = rows.generation
        if !ids.isEmpty { loadToolResults(ids, false) }
    }

    /// `row` was opened or closed: what it shows now may have been left out.
    func requestLeftOutResults(of row: TranscriptRow) {
        guard let loadToolResults else { return }
        let ids = leftOutResults(in: CollectionOfOne(row))
        if !ids.isEmpty { loadToolResults(ids, false) }
    }

    private func leftOutResults(in rows: some Sequence<TranscriptRow>) -> [String] {
        LeftOutResults.ids(in: rows) { rowState.isExpanded($0, default: false) }
    }

    /// The host is shown another agent (ADR 0016, #793): it starts over as a new one would, in the update that calls
    /// this. The previous agent's position, pin, expanded rows and request baselines go to its memory first
    /// (`keepInMemory`, #795); then nothing of it stays here or is still to come (`agentEpoch`: its landings, Load
    /// earlier, height animations), and the update resumes the new agent where it was left (`resume`). The agent's
    /// store keeps its layouts. New per-agent state is kept in the memory or cleared here (the view clears its own).
    func retarget() {
        keepInMemory()
        agentEpoch += 1
        endFoldSlide()
        pendingHeightChanges.removeAll()
        expansions.removeAll()
        layouts.drawn.removeAll()
        layouts.pendingLandings.removeAll()
        endScrollAnimation()  // nothing waits for it now
        stopFollow()
        bottomPadding.clear()
        // A scroll the person has under way is the view's, not the agent's.
        let userScrolling = scroller.pin.userScrolling
        scroller = TranscriptScroller()
        scroller.pin.userScrolling = userScrolling
        hasUpdated = false
        hasFilled = false
        sentBeforeFill = false
        quietRows.removeAll()
        holdableReply = nil
        loadEarlierAnchor = nil
        loadEarlierFinished = false
        loadEarlierTask = nil  // its end is the other agent's (`agentEpoch`)
        loadEarlierFromBottom = false
        landedRowID = nil
        archivableLanding = nil
        autoLoadPaused = false
        chainedLoads = 0
        fillLoads = 0
        isFilling = false
        fillPaused = false
        searchedGeneration = 0
        checksNearTopOnLanding = false
        revealedRowID = nil
        clearHighlight()
        rowState.reset()
    }

    /// The host leaves the shown agent (another agent, the host goes away, or another host takes its memory): the
    /// memory takes where it was left. Only while this host holds it: one made for the agent since (a moved tab, made
    /// before this one is dismantled) has the memory from then on.
    func keepInMemory() {
        guard hasUpdated, let memory, memory.holder === memoryHolder else { return }
        memory.kept = TranscriptScroller.kept(currentAnchor())
        memory.rows = rowState.snapshot()
        memory.followRequest = lastFollowRequest
        memory.jumpRequest = lastJumpRequest
        memory.holder = nil
    }

    /// The host shows an agent (first update since a retarget or since it was made): its expanded rows before any is
    /// laid out, and the anchor to restore (`TranscriptScroller.resuming`; nil: the bottom) for this update's commit, so
    /// the first frame showing the agent shows where it was left. Another host still holding the memory keeps into it
    /// first.
    func resume(_ update: Update) -> TranscriptScroller.Anchor? {
        guard let memory = update.memory else { return nil }
        if let holder = memory.holder, holder !== memoryHolder { holder.keepInMemory() }
        memory.holder = memoryHolder
        let ids = memory.rows.isEmpty ? nil : keptIDs(update.rows)
        if let ids { rowState.restore(memory.rows, keeping: ids) }
        let requested = update.followRequest != memory.followRequest || update.jumpRequest != memory.jumpRequest
        let rows = update.rows
        let showsLoadEarlier = update.showsLoadEarlier
        let anchor = TranscriptScroller.resuming(memory.kept, requested: requested) { id in
            id == TranscriptItem.bottomID || (id == TranscriptItem.loadEarlierID && showsLoadEarlier)
                || (ids?.contains(id) ?? rows.reversed().contains { $0.id == id })
        }
        if anchor != nil { scroller.release() }
        return anchor
    }

    /// Brings the items in line with `rows`: nothing for the rows applied last, their hint's rows when they follow them
    /// (#628), else every item compared. `replacing` (a retarget): every item replaced, whatever ids the rows share with
    /// the last ones. `resuming`: the anchor the commit restores instead of the current one (the agent shown again
    /// where it was left).
    func applyRows(_ rows: TranscriptRows, leading: Int, replacing: Bool, resuming: TranscriptScroller.Anchor?) -> TranscriptItemDiff {
        self.rows = rows
        let hasView = viewport?.hasView ?? false
        defer { (appliedGeneration, appliedLeading) = (hasView ? rows.generation : 0, leading) }
        if replacing {
            // Another agent's rows: none is the row it shares an id with.
            let newItems = TranscriptItem.items(rows: rows, showsLoadEarlier: leading == 1)
            let diff = TranscriptItemDiff.fullReplace(items, newItems)
            commit(diff, keepingRowViews: heightAnimationsRunning == 0, resuming: resuming) { store.replace(with: newItems) }
            return diff
        }
        let follows = rows.generation != 0 && leading == appliedLeading && hasView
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

    /// Makes the change to the items (`change`) and updates the view, keeping the reading position.
    /// `keepingRowViews` (a retarget's full replace, #816): the shown row views take the new rows instead of a reload.
    private func commit(
        _ diff: TranscriptItemDiff, keepingRowViews: Bool = false, resuming: TranscriptScroller.Anchor? = nil,
        change: () -> TranscriptItemStore.Previous
    ) {
        guard let viewport, viewport.hasView else { return }
        let current = currentAnchor()
        let slide = beginFoldSlide(diff)
        let loadTop = loadEarlierAnchor.flatMap { indexByID[$0.id] }.map { top(ofItem: $0) }
        isAdjusting = true
        let shownRow = diff.inserted.isEmpty ? nil : firstShownRowID()
        // Copy-on-write: what the change replaces, for the gaps it moves (`noteMovedGaps`).
        let before = (items: items, index: indexByID)
        let previous = change()
        let archivable = archivableLanding
        findArchivableLanding(diff)
        let anchor = loadEarlierAnchorIfPrepending(diff, from: current, top: loadTop) ?? resuming ?? current
        noteHoldableReply(diff)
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
            rowState.prune(keeping: keptIDs(rows))
        }
        // A fold's rows are laid out before they show (closing forgot their layouts): placeholders would take their
        // heights in the middle of the slide.
        if isTogglingFold { layOutNow(diff.inserted, waiting: foldBudget) }
        if isPickingImage { layOutNow(diff.reloaded, waiting: foldBudget) }
        // Before the view asks for heights: rows the store has laid out show drawn at once (a warm agent: every row).
        requestLayouts(diff.isFullReplace ? nil : diff.inserted.union(diff.reloaded))
        // Rows coming above the top shown one (Load earlier), or in its place: the view is not told where (#991).
        let insertsAbove = shownRow.map { id in indexByID[id].map { shown in diff.inserted.contains { $0 < shown } } ?? true } ?? false
        // During an animated height change only a reload will do (#816): the view settles its rows by index at its end.
        let renumbers = diff.isFullReplace ? keepingRowViews : insertsAbove && heightAnimationsRunning == 0
        let mode: TranscriptCommitMode
        if renumbers {
            mode = .renumber
        } else if diff.isFullReplace || insertsAbove {
            counters.fullReloads += 1
            mode = .reload
        } else {
            mode = .incremental
        }
        viewport.apply(diff, mode: mode, fading: diff.isFullReplace ? IndexSet() : fadingOut(diff, before: before.items))
        if mode == .incremental { noteMovedGaps(diff, before: before.items, beforeIndex: before.index) }
        viewport.fitDocument()
        if isTogglingFold, let anchor { padCollapse(keeping: anchor) }
        // Rows added or changed in place slide into view while pinned; a full replace (first fill, retarget) snaps.
        restore(anchor, eligible: previous.existed, slides: commitSlides && !diff.isFullReplace)
        reanchorLoadEarlier()
        isAdjusting = false
        if archivable != archivableLanding {
            // The card that loses the button is a row the change left alone.
            let moved = IndexSet([archivable, archivableLanding].compactMap { $0.flatMap { indexByID[$0] } })
            if !moved.isEmpty { viewport.refreshCells(moved, turning: false) }
        }
        observeGeometry()
        if let slide {
            runFoldSlide(from: slide)
        }
    }

    /// Looks for the latest landing only when the change could have moved it: a streamed row never scans the transcript.
    private func findArchivableLanding(_ diff: TranscriptItemDiff) {
        func offersArchive(_ item: TranscriptItem) -> Bool? {
            guard case .row(.agentNotice(_, let notice)) = item else { return nil }
            return notice.landing.flatMap(LandingCard.offersArchive)
        }
        let gone = archivableLanding.map { indexByID[$0] == nil } ?? false
        guard diff.isFullReplace || gone
            || diff.inserted.union(diff.reloaded).contains(where: { items.indices.contains($0) && offersArchive(items[$0]) != nil }) else { return }
        archivableLanding = nil
        for item in items.reversed() {
            guard let offers = offersArchive(item) else { continue }
            if offers { archivableLanding = item.id }
            return
        }
    }

    /// Where the items end, the bottom padding (#913) aside: never the document's height (a table stretches to its view).
    var rowsEnd: Double {
        guard let viewport, !items.isEmpty else { return 0 }
        return viewport.top(ofItem: items.count - 1) + viewport.shownHeight(ofItem: items.count - 1) - bottomPadding.height
    }

    /// The removed items that fade out (#186): queued prompts (sent or cancelled), which faded in; never under Reduce
    /// Motion. Other rows go at once, as the change is applied.
    private func fadingOut(_ diff: TranscriptItemDiff, before: [TranscriptItem]) -> IndexSet {
        guard !reduceMotion else { return IndexSet() }
        return diff.removed.filteredIndexSet { index in
            guard before.indices.contains(index), case .row(.queued) = before[index] else { return false }
            return true
        }
    }

    /// Rows the change left in place whose neighbour below changed (#1338: a row came, went or became another kind; the
    /// last row's became another's): their gap, so their height, moved; the view takes it (inserted and reloaded rows
    /// it asks itself). Only the row above each change can move: O(changes), never a walk of every row (a streamed
    /// chunk commits a reload).
    private func noteMovedGaps(_ diff: TranscriptItemDiff, before: [TranscriptItem], beforeIndex: [String: Int]) {
        let changed = diff.inserted.union(diff.reloaded)
        var candidates = IndexSet(changed.compactMap { $0 > 0 ? $0 - 1 : nil })
        for removed in diff.removed where removed > 0 && removed - 1 < before.count {
            if let index = indexByID[before[removed - 1].id] { candidates.insert(index) }
        }
        var moved = IndexSet()
        for index in candidates where !changed.contains(index) && items.indices.contains(index) {
            guard case .row(let row) = items[index], let old = beforeIndex[row.id] else { continue }
            if Self.gap(belowItem: old, in: before) != gap(belowItem: index) { moved.insert(index) }
        }
        if !moved.isEmpty { viewport?.noteHeights(ofItems: moved, includingTop: false, duration: 0, completion: nil) }
    }

    /// The first row in view (not Load earlier, which stays above what a page prepends).
    func firstShownRowID() -> String? {
        guard let shown = viewport?.itemsInView() else { return nil }
        for index in shown where items.indices.contains(index) {
            if case .row(let item) = items[index] { return item.id }
        }
        return nil
    }

    /// Load earlier's anchor, once rows land above its row (an append while the page loads must not use it up) or a page
    /// folds it away or renames its group (#1610, `restore`). `top`: its row's before the change; it keeps that distance
    /// from the viewport top. A view scrolled past it reads another row, which is the one to keep: nil.
    private func loadEarlierAnchorIfPrepending(
        _ diff: TranscriptItemDiff, from current: TranscriptScroller.Anchor?, top: Double?
    ) -> TranscriptScroller.Anchor? {
        guard var anchor = loadEarlierAnchor, !isTogglingFold else { return nil }
        var landed: String? = anchor.id
        if let row = indexByID[anchor.id] {
            guard let first = diff.inserted.first, first < row else { return nil }
        } else {
            guard firstUnfoldedCall != loadEarlierFirstCall else { return nil }
            landed = TranscriptScroller.groups(in: items, holdingCallOf: anchor.id).keys.first ?? closedFoldHiding(anchor.id)
            guard landed != nil else { return nil }
        }
        loadEarlierAnchor = nil
        // A fill's page (#1704): the view keeps the bottom.
        if isFilling, scroller.pin.isPinned { return nil }
        if let current {
            if let top { anchor.top = top }
            anchor.offsetFromTop = anchor.top - (current.top - current.offsetFromTop)
            if anchor.offsetFromTop < 0 { return nil }
        }
        landedRowID = landed
        loadEarlierFromBottom = false  // the page shows something: the view stays with the person's reading
        return anchor
    }

    /// While the page still loads, a fold toggled or a reply folding the anchor's row away: the row it lands above is
    /// another one now.
    private func reanchorLoadEarlier() {
        guard let anchor = loadEarlierAnchor, isTogglingFold || indexByID[anchor.id] == nil, let index = firstLoadedRow else { return }
        loadEarlierAnchor = TranscriptScroller.Anchor(id: items[index].id, offsetFromTop: 0, top: top(ofItem: index))
    }

    /// The first loaded row's call (else its id): another once an older page is in, the same when its group is made.
    private var firstUnfoldedCall: String? { unfoldedRows?.first.map { $0.toolRows.first?.id ?? $0.id } }

    /// A page is in: the next one while the view is still near the top; else a load begun at the bottom that showed
    /// nothing new goes back to it.
    private func earlierLanded() {
        loadEarlierIfNearTop(chained: true)
        guard loadEarlierTask == nil else { return }
        guard loadEarlierFromBottom else { return fillIfShort() }
        loadEarlierFromBottom = false
        scroller.follow()
        scrollToBottom(animated: false)
        publishPin()
    }

    /// The first row a page lands above: past a cut turn's prompt and fold line, which stay over what it brings (#1610).
    private var firstLoadedRow: Int? {
        guard let first = items.firstIndex(where: { if case .row = $0 { true } else { false } }) else { return nil }
        guard let cutTurn, items[first].id == cutTurn.prompt.id, items.indices.contains(first + 2),
              case .row(.turnFold) = items[first + 1], case .row = items[first + 2] else { return first }
        return first + 2
    }

    // MARK: Load earlier

    /// Load earlier pressed: stop following, load the older page, and keep the row that was first at the top. Loading by
    /// scrolling starts over (after a failure too). Returns the load (tests wait for it); nil: no load to run.
    @discardableResult func loadEarlier(_ loadOlder: (@MainActor @Sendable () async -> Bool)?) -> Task<Void, Never>? {
        autoLoadPaused = false
        chainedLoads = 0
        // Pressed while a page loads (begun by scrolling): that load is the press's.
        if let loadEarlierTask { return loadEarlierTask }
        return startLoadEarlier(loadOlder)
    }

    /// #1531: the person scrolled (or a page landed, `chained`) with the view within `autoLoadDistance` viewports of the
    /// top: the older page loads as if Load earlier were pressed. Never while pinned (a short window fits the view, so a
    /// scroll that isn't the person's, a layout or an inset, finds it near the top: the person's scroll up unpins, a
    /// press releases), while one loads, after a failure, or past `maxChainedLoads` landings in a row.
    func loadEarlierIfNearTop(chained: Bool = false) {
        guard canLoadByItself, !scroller.pin.isPinned, let viewport,
              viewport.visibleTop < viewport.viewportHeight * Self.autoLoadDistance else { return }
        if chained {
            guard chainedLoads < Self.maxChainedLoads else { return }
            chainedLoads += 1
        }
        startLoadEarlier(loadOlder)
    }

    /// Whether row `id` stands at a real height, not a placeholder's.
    func hasKnownHeight(rowID id: String) -> Bool {
        guard let index = indexByID[id] else { return false }
        if case .waiting(.none) = kind(ofItem: index) { return false }
        return true
    }

    /// #1704: a pinned transcript shorter than its view (a long turn folds a whole window of items to a few lines) loads
    /// older pages until it fills it, at most `maxFillLoads` since the agent was shown, and stays at the bottom. A page
    /// that adds no height doesn't end it. Waits for the rows' real heights and the last page's rows; a failed load ends it.
    func fillIfShort() {
        guard fillsShortViews, !fillPaused, fillLoads < Self.maxFillLoads, scroller.pin.isPinned, loadEarlierAnchor == nil, canLoadByItself,
              TranscriptScroller.hasContent(items), let viewport, viewport.viewportHeight > 0, width > 0,
              rowsEnd < viewport.viewportHeight,
              items.allSatisfy({ if case .row(let row) = $0 { hasKnownHeight(rowID: row.id) } else { true } }) else { return }
        fillLoads += 1
        startLoadEarlier(loadOlder, fills: true)
    }

    /// #1704: the person scrolled up with the view at the top of the rows (a wheel, a pull past the top): the older page
    /// loads as if Load earlier were pressed, even when everything fits the view and nothing can scroll.
    func pulledUpAtTop() {
        guard canLoadByItself, visibleTop <= 1 else { return }
        startLoadEarlier(loadOlder)
    }

    /// Whether a page may load with no press: there is one, none is on its way, and none failed since the last press.
    private var canLoadByItself: Bool {
        guard loadOlder != nil, case .loadEarlier = items.first, loadEarlierTask == nil, !isLoadingOlder, !autoLoadPaused,
              viewport?.hasView == true else { return false }
        return true
    }

    /// `fills`: a fill's (#1704), which leaves the view following the bottom.
    @discardableResult private func startLoadEarlier(
        _ loadOlder: (@MainActor @Sendable () async -> Bool)?, fills: Bool = false
    ) -> Task<Void, Never>? {
        guard let loadOlder else { return nil }
        counters.earlierLoads += 1
        isFilling = fills
        if !fills {
            revealedRowID = nil
            if scroller.pin.isPinned { loadEarlierFromBottom = true }
            scroller.release()
            publishPin()
        }
        loadEarlierFinished = false
        checksNearTopOnLanding = false
        loadEarlierFirstCall = firstUnfoldedCall
        if let index = firstLoadedRow {
            loadEarlierAnchor = TranscriptScroller.Anchor(id: items[index].id, offsetFromTop: 0, top: top(ofItem: index))
        }
        let task = Task { [weak self, epoch = agentEpoch] in
            // Nothing prepended (failure, stale page, cancellation): leave the scroll position alone.
            let loaded = await loadOlder()
            // Another agent's since: the anchor there is not this load's.
            guard let self, self.agentEpoch == epoch else { return }
            self.loadEarlierTask = nil
            if !loaded {
                self.loadEarlierAnchor = nil
                self.loadEarlierFromBottom = false
                if fills { self.fillPaused = true } else { self.autoLoadPaused = true }
            } else if self.loadEarlierAnchor != nil {
                self.loadEarlierFinished = true  // the page lands in the next update, which checks the top
                self.checksNearTopOnLanding = true
            } else {
                // The prepending update came before the load returned: its rows are in.
                self.onNextTurn { core in core.earlierLanded() }
            }
        }
        loadEarlierTask = task
        return task
    }

    // MARK: Helpers

    /// Runs `work` on the next run-loop turn (counted: `nextTurnBlocks`); false: no viewport, nothing queued (a flag
    /// marking it scheduled must stay clear).
    @discardableResult
    func onNextTurn(_ work: @escaping @MainActor (TranscriptHostCore) -> Void) -> Bool {
        guard let viewport else { return false }
        counters.nextTurnBlocks += 1
        viewport.perform { [weak self] in
            if let self { work(self) }
        }
        return true
    }

    /// How much work the host has done: a count that keeps rising while nothing changes is a feedback loop.
    struct Counters {
        var updates = 0, heightPasses = 0, heightChanges = 0, viewRequests = 0
        var scrolls = 0, nextTurnBlocks = 0, animationSteps = 0, placeholders = 0
        /// Slides to a new bottom begun while pinned (#233), and their frames.
        var followSlides = 0, followFrames = 0
        /// Height changes noted inside an animation, and the duration of the last one.
        var heightAnimations = 0, lastHeightAnimationDuration = 0.0
        /// Rows a width pass told the view about.
        var widthNotedRows = 0
        /// Items compared to find what an update changed (#628): all of them without a change hint.
        var itemsCompared = 0
        /// Older-page loads begun (#1531: pressed or by scrolling).
        var earlierLoads = 0
        /// Drawn cells made (ADR 0014).
        var drawnCellsMade = 0
        /// Drawn cells handed to the view, and times a drawn cell took the surface's context: equal while no cell is
        /// configured twice (#793).
        var drawnCellsShown = 0, cellConfigures = 0
        /// Rows asked of the layout store, and layouts applied as they landed.
        var layoutRequests = 0, landings = 0
        /// Rows laid out on main for the view's next frame (`layOutInView`, a width step).
        var layoutsNow = 0
        /// Every row view purged and made again (a first fill, a clear; a retarget only during an animated height
        /// change, #816).
        var fullReloads = 0
        /// The window shown again (#888), and what it found then: placeholders whose layout had landed, drawn cells
        /// holding no drawing.
        var wakes = 0, wakeStalePlaceholders = 0, wakeUndrawnCells = 0
        /// Shown rows found out of step with their rects or layouts (#944, `checkGeometry`), each counted once.
        var geometryMismatches = 0
    }
}

// MARK: Row menu

extension TranscriptHostCore {
    /// Item `index`'s menu now with `link` under the press (`TranscriptRowMenu`): the link's items, then a message row's
    /// actions; empty past the items or on an item that is no row. iOS shows it on a long-press (`TranscriptCollection`,
    /// #1084, #985): its drawn rows have no strip.
    func rowMenu(ofItem index: Int, link: URL?, context: MessageActionContext) -> TranscriptRowMenu {
        guard items.indices.contains(index), case .row(let row) = items[index] else {
            return TranscriptRowMenu(link: nil, opensLinks: true, actions: [])
        }
        return TranscriptRowMenu(row: row, link: link, opensLinks: true, context: context)
    }
}
