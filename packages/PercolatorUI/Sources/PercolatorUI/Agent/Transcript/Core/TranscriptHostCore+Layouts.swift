import Foundation
import PercolatorProtocol

/// Rows over layouts (ADR 0014, #733): what each row shows (drawn or waiting for its layout), asking the agent's store
/// for layouts and applying them as they land, together, keeping the pinned bottom or the reading position.
extension TranscriptHostCore {
    /// How a row shows now.
    enum RowKind {
        /// Laid out at its content and the column: a drawn cell at the layout's height.
        case drawn(RowLayout)
        /// Not laid out yet at its content or the column: the layout it last drew (until its own lands), else an empty
        /// placeholder at `TranscriptColumn.placeholderHeight`.
        case waiting(RowLayout?)
        /// The one hosted row (#939): the request's own cell at its card's height, never its empty layout (#952: a kept
        /// row view's drawn cell took it and drew nothing).
        case hosted(PendingQuestion)
    }

    struct LayoutState {
        /// The layout each drawn row last showed (any version or column): shown until its current one lands.
        var drawn: [String: RowLayout] = [:]
        var pendingLandings = Set<String>(), landingPassScheduled = false
        /// The context and store every row was last asked in (weak: a dropped store's successor may reuse its
        /// address); partially: a live resize step asked only rows near the viewport.
        var requestedContext: TranscriptLayoutContext?, requestedPartially = false
        weak var requestedStore: TranscriptLayoutStore?
        /// The rows' width when the divider drag now on began (`TranscriptResizeSteps`); nil: none is.
        var dragRest: Double?
    }

    /// The store the host asks to lay out: the agent's (looked up per use, made if none), else one of its own.
    var layoutStore: TranscriptLayoutStore { layoutSource?.store ?? ownLayoutStore }

    /// The store rows are read from: never made by a read (nil: the agent has none now, every row waits).
    var readableLayoutStore: TranscriptLayoutStore? { layoutSource.map(\.existingStore) ?? ownLayoutStore }

    /// The width rows lay out in (0: not sized yet).
    var width: Double { viewport?.viewportWidth ?? 0 }

    var isInLiveResize: Bool { viewport?.isInLiveResize ?? false }

    /// What every row's layout depends on now. Before the view has a width: the conversation column's.
    var layoutContext: TranscriptLayoutContext {
        TranscriptLayoutContext(
            width: TranscriptColumn.contentWidth(forColumn: width > 0 ? width : Double(ContentWidth.conversation)),
            bodySize: bodySize, linkingFiles: linksFiles, showsCost: ProviderInfo.showsCost(providerInfo), diffRoot: diffRoot
        )
    }

    /// What row `index`'s layout depends on now: `layoutContext`, but a step's width while a divider is dragged and the
    /// row keeps to a side.
    func layoutContext(ofItem index: Int) -> TranscriptLayoutContext {
        guard let step = steppedContext, steps(items[index].id) else { return layoutContext }
        return step
    }

    /// The context of the rows that step, while a divider is dragged.
    private var steppedContext: TranscriptLayoutContext? {
        guard let rest = layouts.dragRest else { return nil }
        var context = layoutContext
        context.width = TranscriptResizeSteps.width(room: context.width, rest: rest)
        return context
    }

    private func steps(_ id: String) -> Bool { layouts.drawn[id]?.resizeSide != nil }

    /// A divider drag began: rows step from the width they have.
    func beginSteps() { layouts.dragRest = width > 0 ? layoutContext.width : nil }

    /// The drag ended: every row takes the column's width again, those out of view too (asked at a step's width while it
    /// was on). Returns whether rows were stepping.
    func endSteps() -> Bool {
        guard layouts.dragRest != nil else { return false }
        layouts.dragRest = nil
        layouts.requestedContext = nil
        return true
    }

    /// Layouts landed but not applied yet.
    var hasPendingLandings: Bool { !layouts.pendingLandings.isEmpty || layouts.landingPassScheduled }

    /// How row `index` (an item that is a `.row`) shows now.
    func kind(ofItem index: Int) -> RowKind {
        if case .row(.pendingQuestion(let pending)) = items[index] { return .hosted(pending) }
        let id = items[index].id
        // Landed but not applied (a Jump to latest holds it): the row stays as shown, whatever the view asks when (it
        // asks a row's height lazily, as it scrolls into view): the landing pass moves it.
        if layouts.pendingLandings.contains(id) { return .waiting(layouts.drawn[id]) }
        if let layout = readableLayoutStore?.layout(id: id, version: versions[index], in: layoutContext(ofItem: index)) { return .drawn(layout) }
        return .waiting(layouts.drawn[id])
    }

    /// Item `index`'s height: a row's own (a drawn row its layout's in its expansion) + its gap below it
    /// (`gap(belowItem:)`), the spacers' and Load earlier's.
    func height(ofItem index: Int) -> Double {
        switch items[index] {
        // The last row carries the edge (`TranscriptGap.bottom`); the spacer is never 0 (`NSTableView` throws on a 0 pt
        // row), by a constant so a change of the inset moves the end by exactly that.
        case .bottom: return Self.endSpacer + obscuredBottom + bottomPadding.height
        case .loadEarlier: return viewport?.loadEarlierHeight ?? 0
        case .row: break
        }
        return contentHeight(ofItem: index) + gap(belowItem: index)
    }

    /// Row `index`'s own height, over its gap.
    private func contentHeight(ofItem index: Int) -> Double {
        switch kind(ofItem: index) {
        case .hosted(let pending): return viewport?.hostedHeight(pending) ?? 1
        case .drawn(let layout), .waiting(.some(let layout)): return layout.height(expansion(of: layout))
        case .waiting(.none): return TranscriptColumn.placeholderHeight
        }
    }

    /// The space at the bottom of row `index`, under its content (#1338): `TranscriptGap` between it and the row below;
    /// the last row's is `TranscriptGap.below(last:)`. A row owns the gap under it: its message strip, its hover and its
    /// accessibility elements stay inside its own cell. Other items have none.
    func gap(belowItem index: Int) -> Double { Self.gap(belowItem: index, in: items) }

    /// `gap(belowItem:)` in `items` (the items before a change too).
    static func gap(belowItem index: Int, in items: [TranscriptItem]) -> Double {
        guard items.indices.contains(index), case .row(let row) = items[index] else { return 0 }
        guard index + 1 < items.count, case .row(let below) = items[index + 1] else { return TranscriptGap.below(last: row) }
        return TranscriptGap.between(row, below)
    }

    /// The space above row `index`'s content: the row above's gap below it; Load earlier's `TranscriptGap.related`;
    /// the top spacer's for the first. Where a row is scrolled to (a jump, a held follow) keeps that much above it.
    func gap(aboveItem index: Int) -> Double {
        guard index > 0, items.indices.contains(index) else { return 0 }
        if case .loadEarlier = items[index - 1] { return TranscriptGap.related }
        return gap(belowItem: index - 1)
    }

    /// The view's top inset: the top spacer, under a top bar too (#886).
    var topInset: Double { TranscriptGap.top + obscuredTop }

    /// Asks the store for the layouts of `indices` (nil: every row, and the rows are then all asked in this context and
    /// store), newest first.
    /// A view not sized yet (a new table's first update) asks for nothing: its first width pass asks for every row at the
    /// width it has (#1148: asked at the conversation column's, every row was asked again at the real one).
    func requestLayouts(_ indices: IndexSet?) {
        if viewport?.hasView == true, width <= 0 { return }
        if indices == nil { noteAllRequested() }
        let groups = rowsByContext(indices ?? IndexSet(items.indices))
        guard groups.contains(where: { !$0.rows.isEmpty }) else { return }
        counters.layoutRequests += groups.reduce(0) { $0 + $1.rows.count }
        // A landing for an agent the host has left since is not its row's (the ids may be shared).
        layoutStore.request(groups, for: self) { [weak self, epoch = agentEpoch] id in
            if let self, self.agentEpoch == epoch { self.layoutLanded(id) }
        }
    }

    /// The rows of `indices` with their versions, by the context each lays out in: the column's and, during a
    /// drag, the step's (either may have none: the store keeps both contexts' layouts).
    private func rowsByContext(_ indices: IndexSet) -> [TranscriptLayoutStore.RowsInContext] {
        var full: [(TranscriptRow, Int)] = [], stepped: [(TranscriptRow, Int)] = []
        let column = layoutContext
        guard let step = steppedContext else {
            return [(column, indices.compactMap { index in
                guard index < items.count, case .row(let row) = items[index] else { return nil }
                return (row, versions[index])
            })]
        }
        for index in indices {
            guard index < items.count, case .row(let row) = items[index] else { continue }
            if steps(row.id) { stepped.append((row, versions[index])) } else { full.append((row, versions[index])) }
        }
        return step == column ? [(column, full + stepped)] : [(column, full), (step, stepped)]
    }

    /// The rows in view lay out at the current context now, in parallel, waiting up to `budget` (a width step:
    /// `resizeStepBudget`, so they rewrap in the frame that shows the new width, not a few frames later as queued builds
    /// land); rows slower than that land after it. The rest wait for the resize to end (`requestLayoutsIfStale`).
    func layOutInView(waiting budget: Duration) {
        guard let viewport, viewport.hasView else { return }
        let built = layOutNow(IndexSet(integersIn: viewport.itemsInView()), waiting: budget)
        guard !built.isEmpty else { return }
        // Their cells show them now (the caller notes the heights); a landing an earlier request waited for finds them
        // shown already.
        let shown = IndexSet(built.compactMap { indexByID[$0] })
        for index in shown {
            if case .drawn(let layout) = kind(ofItem: index) { layouts.drawn[layout.id] = layout }
        }
        viewport.refreshCells(shown, turning: false)
    }

    /// `indices`' rows lay out now, in parallel, waiting up to `budget`; returns those done, slower ones land later.
    @discardableResult func layOutNow(_ indices: IndexSet, waiting budget: Duration) -> Set<String> {
        guard width > 0 else { return [] }
        let built = layoutStore.layOutNow(rowsByContext(indices), for: self, budget: budget) { [weak self, epoch = agentEpoch] id in
            if let self, self.agentEpoch == epoch { self.layoutLanded(id) }
        }
        counters.layoutsNow += built.count
        return built
    }

    /// The column, the file linking or the store changed (a dropped store's successor included): every row is asked for
    /// again and shown cells follow. During a live resize none (the step lays out the rows in view); all once it ends.
    func requestLayoutsIfStale() {
        let store = layoutStore
        guard layouts.requestedContext != layoutContext || layouts.requestedStore !== store else { return }
        viewport?.noteGeometryChange("context")
        if isInLiveResize {
            // The rows in view were asked by the step (`layOutInView`); rows around them would be stale by the next step,
            // their builds competing with its: they wait for the end.
            layouts.requestedContext = layoutContext
            layouts.requestedStore = store
            layouts.requestedPartially = true
        } else {
            requestLayouts(nil)
        }
        viewport?.refreshCells(nil, turning: false)
        // A context shown before (#944: file linking off and on again): the store's layouts in it show at once and are
        // never delivered as landings, so their rows take their heights here. A live resize's width pass notes its own.
        if !isInLiveResize { noteChangedHeights() }
    }

    /// Rows whose height (`height(ofItem:)`) is no longer the view's take it, the anchor or the bottom kept.
    private func noteChangedHeights() {
        guard let viewport, viewport.hasView else { return }
        var changed = IndexSet()
        for index in items.indices {
            guard case .row = items[index] else { continue }
            if abs(height(ofItem: index) - viewport.shownHeight(ofItem: index)) >= 0.5 { changed.insert(index) }
        }
        changeHeights(changed)
    }

    /// Every row has been asked for in the current context and store.
    private func noteAllRequested() {
        layouts.requestedContext = layoutContext
        layouts.requestedStore = layoutStore
        layouts.requestedPartially = false
    }

    /// A layout landed (on main, from the store): applied with any others on the next turn, in one height pass.
    func layoutLanded(_ id: String) {
        layouts.pendingLandings.insert(id)
        scheduleLandingPassIfNeeded()
    }

    /// Landings waiting (a Jump to latest held them) get their pass.
    func scheduleLandingPassIfNeeded() {
        guard !layouts.pendingLandings.isEmpty, !layouts.landingPassScheduled, let viewport else { return }
        layouts.landingPassScheduled = true
        viewport.perform { [weak self] in self?.applyLandings() }
    }

    /// The landing pass: rows whose layouts landed since the last one take them, in one height change.
    func applyLandings() {
        layouts.landingPassScheduled = false
        // Jump to latest's target is the bottom as it is: heights moving under it wait for it to end
        // (`scheduleLandingPassIfNeeded`).
        guard !isAnimatingScroll else { return }
        let ids = layouts.pendingLandings
        layouts.pendingLandings.removeAll()
        var changed = IndexSet()
        // A newer version of a row drawn at this width (a streamed chunk, a tool's result) slides a pinned view (#233);
        // a placeholder's first layout or a resize's snaps, unless a slide is under way.
        var grows = false
        for id in ids {
            // A row gone, or a landing for a column left behind since: nothing to show.
            guard let index = indexByID[id], case .drawn(let layout) = kind(ofItem: index) else { continue }
            // A catch-up's row lands as loaded ones do, even after the update that ended the catch-up.
            if let shown = layouts.drawn[id], shown.context == layout.context, shown.version != layout.version,
               !quietRows.contains(id) { grows = true }
            layouts.drawn[id] = layout
            changed.insert(index)
        }
        guard !changed.isEmpty else { return }
        defer { fillIfShort() }
        counters.landings += changed.count
        viewport?.noteGeometryChange("landings \(changed.count)")
        viewport?.refreshCells(changed, turning: false)
        // A catch-up's rows land as loaded ones do: snapped.
        changeHeights(changed, slides: grows && !isCatchingUp)
    }

    /// A drawn row's expansion (`TranscriptRowState`, each key's default: thoughts and prompts start collapsed, a tool
    /// per `ToolSummary.opensExpanded`).
    func expansion(of layout: RowLayout) -> Expansion {
        layout.expansion { rowState.isExpanded($0, default: $1) }
    }

    /// Whether row `id` draws without a reveal: a catch-up's row whose current version hasn't shown yet.
    func isQuiet(_ id: String) -> Bool { quietRows.contains(id) }

    /// Item `index` showed `layout`: at its current version, its catch-up is spent (later chunks are live again).
    func spendQuiet(_ index: Int, shown layout: RowLayout) {
        if layout.version == versions[index] { quietRows.remove(items[index].id) }
    }

    /// Row `id` shows `layout` now (a cell took it): kept until its current one lands; an entering row's entrance spent.
    /// Returns whether it entered live (#856).
    func shows(_ layout: RowLayout, id: String) -> Bool {
        layouts.drawn[id] = layout
        counters.drawnCellsShown += 1
        return enteringLive.remove(id) != nil
    }

    /// Forgets layouts and kinds of rows that are gone, here and in the agent's store (unless another window shows them).
    func pruneLayouts(keeping ids: Set<String>) {
        readableLayoutStore?.retain(ids: ids, for: self)
        layouts.drawn = layouts.drawn.filter { ids.contains($0.key) }
        layouts.pendingLandings.formIntersection(ids)
        viewport?.pruned(keeping: ids)
    }
}
