#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol

/// Rows over layouts (ADR 0014, #733): what each row shows (drawn or waiting for its layout), asking the agent's store
/// for layouts and applying them as they land, together, keeping the pinned bottom or the reading position.
extension TranscriptTableCoordinator {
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
    }

    /// The store the table asks to lay out: the agent's (looked up per use, made if none), else one of its own.
    var layoutStore: TranscriptLayoutStore { layoutSource?.store ?? ownLayoutStore }

    /// The store rows are read from: never made by a read (nil: the agent has none now, every row waits).
    var readableLayoutStore: TranscriptLayoutStore? { layoutSource.map(\.existingStore) ?? ownLayoutStore }

    /// What every row's layout depends on now. Before the table has a width: the conversation column's.
    var layoutContext: TranscriptLayoutContext {
        TranscriptLayoutContext(
            width: TranscriptColumn.contentWidth(forColumn: width > 0 ? width : Double(ContentWidth.conversation)),
            bodySize: TranscriptType.defaultBodySize, linkingFiles: linksFiles, actionStrip: TranscriptColumn.messageStrip,
            showsCost: ProviderInfo.showsCost(providerInfo), diffRoot: diffOpener?.root
        )
    }

    /// Layouts landed but not applied yet.
    var hasPendingLandings: Bool { !layouts.pendingLandings.isEmpty || layouts.landingPassScheduled }

    /// How transcript row `index` (an item that is a `.row`) shows now.
    func kind(ofItem index: Int) -> RowKind {
        if case .row(.pendingQuestion(let pending)) = items[index] { return .hosted(pending) }
        let id = items[index].id
        // Landed but not applied (a Jump to latest holds it): the row stays as shown, whatever the table asks when (it
        // asks a row's height lazily, as it scrolls into view): the landing pass moves it.
        if layouts.pendingLandings.contains(id) { return .waiting(layouts.drawn[id]) }
        if let layout = readableLayoutStore?.layout(id: id, version: versions[index], in: layoutContext) { return .drawn(layout) }
        return .waiting(layouts.drawn[id])
    }

    /// Asks the store for the layouts of `indices` (nil: every row, and the rows are then all asked in this context and
    /// store), newest first.
    func requestLayouts(_ indices: IndexSet?) {
        if indices == nil { noteAllRequested() }
        let rows: [(TranscriptRow, Int)] = (indices.map(Array.init) ?? Array(items.indices)).compactMap { index in
            guard index < items.count, case .row(let row) = items[index] else { return nil }
            return (row, versions[index])
        }
        guard !rows.isEmpty else { return }
        counters.layoutRequests += rows.count
        // A landing for an agent the table has left since is not its row's (the ids may be shared).
        layoutStore.request(rows, in: layoutContext, for: self) { [weak self, epoch = agentEpoch] id in
            if let self, self.agentEpoch == epoch { self.layoutLanded(id) }
        }
    }

    /// The column, the file linking or the store changed (a dropped store's successor included): every row is asked for
    /// again and shown cells follow. During a live resize only rows near the viewport; the rest once it ends.
    func requestLayoutsIfStale() {
        let store = layoutStore
        guard layouts.requestedContext != layoutContext || layouts.requestedStore !== store else { return }
        noteGeometryChange("context")
        if isInLiveResize {
            requestLayouts(rowsNearViewport())
            layouts.requestedContext = layoutContext
            layouts.requestedStore = store
            layouts.requestedPartially = true
        } else {
            requestLayouts(nil)
        }
        refreshDrawnCells()
        // A context shown before (#944: file linking off and on again): the store's layouts in it show at once and are
        // never delivered as landings, so their rows take their heights here. A live resize's width pass notes its own.
        if !isInLiveResize { noteChangedHeights() }
    }

    /// Rows whose height (`height(ofItem:)`) is no longer the table's take it, the anchor or the bottom kept.
    private func noteChangedHeights() {
        guard let tableView else { return }
        var changed = IndexSet()
        for index in items.indices {
            guard case .row = items[index] else { continue }
            if abs(height(ofItem: index) - Double(tableView.rect(ofRow: index + 1).height)) >= 0.5 { changed.insert(index + 1) }
        }
        changeHeights(changed)
    }

    /// Every row has been asked for in the current context and store.
    private func noteAllRequested() {
        layouts.requestedContext = layoutContext
        layouts.requestedStore = layoutStore
        layouts.requestedPartially = false
    }

    /// Items near the viewport (a live resize asks for these per step, the rest when it ends).
    private func rowsNearViewport() -> IndexSet {
        guard let tableView else { return IndexSet() }
        let near = tableView.rows(in: nearViewport)
        return IndexSet((near.lowerBound ..< near.upperBound).filter { $0 > 0 && $0 <= items.count }.map { $0 - 1 })
    }

    /// A layout landed (on main, from the store): applied with any others on the next turn, in one height pass.
    private func layoutLanded(_ id: String) {
        layouts.pendingLandings.insert(id)
        scheduleLandingPassIfNeeded()
    }

    /// Landings waiting (a Jump to latest held them) get their pass.
    func scheduleLandingPassIfNeeded() {
        guard !layouts.pendingLandings.isEmpty, !layouts.landingPassScheduled else { return }
        layouts.landingPassScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.applyLandings() }
        }
    }

    private func applyLandings() {
        layouts.landingPassScheduled = false
        // Jump to latest's target is the bottom as it is: heights moving under it wait for it to end
        // (`scheduleLandingPassIfNeeded`).
        guard !isAnimatingScroll else { return }
        let ids = layouts.pendingLandings
        layouts.pendingLandings.removeAll()
        var rows = IndexSet()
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
            rows.insert(index + 1)
        }
        guard !rows.isEmpty else { return }
        counters.landings += rows.count
        noteGeometryChange("landings \(rows.count)")
        refreshDrawnCells(rows)
        // A catch-up's rows land as loaded ones do: snapped.
        changeHeights(rows, slides: grows && !isCatchingUp)
    }

    /// Shown cells take their rows' current kind: a drawn cell its layout; a cell of the wrong kind (or another than the
    /// hosted row's own) is replaced.
    /// `only`: these table rows, else every shown row. `turning`: an expansion just changed (its chevron animates).
    func refreshDrawnCells(_ only: IndexSet? = nil, turning: Bool = false) {
        guard let tableView else { return }
        var replace = IndexSet()
        tableView.enumerateAvailableRowViews { rowView, row in
            guard row > 0, row <= items.count, only?.contains(row) ?? true, case .row = items[row - 1] else { return }
            let view = rowView.view(atColumn: 0)
            switch kind(ofItem: row - 1) {
            case .drawn(let layout), .waiting(.some(let layout)):
                if let cell = view as? TranscriptDrawnCell {
                    configure(cell, quiet: isQuiet(items[row - 1].id))
                    cell.show(layout, expansion: expansion(of: layout), animated: turning)
                    spendQuiet(row - 1, shown: layout)
                    cell.selection = textSelection.selection(in: layout.id)
                } else {
                    replace.insert(row)
                }
            case .waiting(.none):
                if !(view is TranscriptPlaceholderCell) { replace.insert(row) }
            case .hosted(let pending):
                if (view as? NSView) !== pendingQuestionCell(pending) { replace.insert(row) }
            }
        }
        guard !replace.isEmpty else { return }
        withoutAnimation { tableView.reloadData(forRowIndexes: replace, columnIndexes: IndexSet(integer: 0)) }
    }

    /// A drawn cell for `layout` (reused, else made).
    func drawnCell(_ layout: RowLayout, id: String) -> TranscriptDrawnCell {
        let cell = tableView?.makeView(withIdentifier: TranscriptDrawnCell.reuseIdentifier, owner: nil) as? TranscriptDrawnCell
            ?? {
                counters.drawnCellsMade += 1
                return TranscriptDrawnCell(frame: .zero)
            }()
        prepare(cell, layout, id: id)
        return cell
    }

    /// `cell` set up to show the row `id` with `layout`: a cell handed to the table, or one a retarget keeps (#816).
    func prepare(_ cell: TranscriptDrawnCell, _ layout: RowLayout, id: String) {
        layouts.drawn[id] = layout
        counters.drawnCellsShown += 1
        if cell.agentEpoch != agentEpoch {
            // Last used for another agent: its row is not this one, even under the same id.
            cell.agentEpoch = agentEpoch
            cell.forgetRow()
        }
        configure(cell, quiet: isQuiet(id))
        cell.onToggle = { [weak self] key, defaultValue in self?.rowState.toggle(key, default: defaultValue) }
        cell.onEnter = { [weak self] id in self?.rowState.markEntered(id) ?? false }
        cell.messageActions = messageActions(forID: id)
        cell.sentAt = indexByID[id].flatMap { index in
            if case .row(let row) = items[index] { MessageTarget(row: row)?.sentAt } else { nil }
        }
        cell.stripReport = chrome.reports[id]
        cell.entersLive = enteringLive.remove(id) != nil
        cell.show(layout, expansion: expansion(of: layout))
        if let index = indexByID[id] { spendQuiet(index, shown: layout) }
        cell.entersLive = false
        cell.selection = textSelection.selection(in: id)
    }

    /// What a drawn cell takes from the surface: files, attachments, Retry, Open in Tasks, Reduce Motion, Copy's pasteboard,
    /// link clicks (#739).
    /// `quiet`: the row shows a catch-up's content (`quietRows`): drawn as laid out, no reveal.
    private func configure(_ cell: TranscriptDrawnCell, quiet: Bool = false) {
        counters.cellConfigures += 1
        cell.openLink = { [weak self] url, commandDown in self?.openLink(url, commandDown: commandDown) }
        cell.files = transcriptFiles
        cell.attachments = transcriptAttachments
        cell.reduceMotion = reduceMotion
        cell.revealsStreaming = textMotion && !quiet
        // Through the coordinator: the surface's current closures, whichever it hands over later.
        cell.retry = retry == nil ? nil : { [weak self] in self?.retry?() }
        cell.openTask = openTask == nil ? nil : { [weak self] key in self?.openTask?(key) }
        cell.taskKeys = taskKeys
        cell.openDiff = diffOpener == nil ? nil : { [weak self] path in self?.diffOpener?.open(path) }
        cell.pasteboard = messageActionContext.pasteboard
        cell.selectionController = textSelection
    }

    /// The table's text selection (#740): drawn rows' layouts and expansion; a change re-shows the rows it touched.
    func makeTextSelection() -> TranscriptSelectionController {
        let controller = TranscriptSelectionController(
            pasteboard: { [weak self] in self?.messageActionContext.pasteboard ?? MessagePasteboard { _ in } },
            layout: { [weak self] id in self?.layouts.drawn[id] },
            expansion: { [weak self] layout in self?.expansion(of: layout) ?? [:] })
        controller.onChange = { [weak self] old, new in self?.selectionChanged(from: old, to: new) }
        return controller
    }

    /// Shown drawn cells of the rows `old` and `new` take the selection.
    private func selectionChanged(from old: TranscriptSelection?, to new: TranscriptSelection?) {
        guard let tableView else { return }
        let rows = Set([old?.row, new?.row].compactMap { $0 })
        tableView.enumerateAvailableRowViews { rowView, _ in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptDrawnCell, let id = cell.rowLayout?.id,
                  rows.contains(id) else { return }
            cell.selection = textSelection.selection(in: id)
        }
    }

    /// A drawn row's expansion (`TranscriptRowState`, each key's default: thoughts and prompts start collapsed, a tool
    /// per `ToolSummary.opensExpanded`).
    func expansion(of layout: RowLayout) -> Expansion {
        layout.expansion { rowState.isExpanded($0, default: $1) }
    }

    /// Whether row `id` draws without a reveal: a catch-up's row whose current version hasn't shown yet.
    private func isQuiet(_ id: String) -> Bool { quietRows.contains(id) }

    /// Item `index` showed `layout`: at its current version, its catch-up is spent (later chunks are live again).
    private func spendQuiet(_ index: Int, shown layout: RowLayout) {
        if layout.version == versions[index] { quietRows.remove(items[index].id) }
    }

    /// Forgets layouts and kinds of rows that are gone, here and in the agent's store (unless another window shows them).
    func pruneLayouts(keeping ids: Set<String>) {
        readableLayoutStore?.retain(ids: ids, for: self)
        layouts.drawn = layouts.drawn.filter { ids.contains($0.key) }
        layouts.pendingLandings.formIntersection(ids)
        textSelection.retain(ids: ids)
    }

}
#endif
