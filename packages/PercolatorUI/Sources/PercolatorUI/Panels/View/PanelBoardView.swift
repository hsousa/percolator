import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel board (spec "Board"): columns side by side, scrolling sideways, cards stacked in each. Dragging a card onto a
/// column or between cards moves it (`PanelTabModel.moveCard`: at once, snapped back when the run fails); a locked column
/// or a disabled card refuses. Arrows move the selection, ⌥⌘←/→ move the selected card, ↵ runs its first action; every
/// card has "Move to…" in its menu. The selected card's detail (#1566) floats over the board's trailing side, or
/// all of it (a narrow Mac region, or expanded), and is a sheet on a narrow touch pane; Space hides and shows it (with a sheet
/// arrows only select), a click on empty space closes it. The keys belong to the board, never to its detail's fields.
///
/// Drag (Mac): one reorder container over every column (`reorderable(collectionID:)` per column), items keyed by
/// `PanelCardDrag` (tab + card), so a card from another panel tab is ignored. Touch (#1423): a long-press lifts a card
/// (`draggable`, refused on drop when it can't move); a drop on a card lands before it, on a column's tail at its end.
/// An empty column's drop area takes drops itself (it has no item to land before).
///
/// Touch at compact width (`PanelGeometry.boardLayout(compact:)` `.pages`): one column per page under a column picker
/// (`PanelBoardPages`); the shown column is client-only and kept across trees by id.
struct PanelBoardView: View {
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    /// A click on a tile or card takes keyboard focus, so arrows and ↵ act on what it selected.
    @FocusState private var focused: Bool
    @Environment(\.surfaceFocusRequest) private var focusRequest
    /// The page picked last (pages layout) and where it was then: a column gone from a new tree shows its neighbour.
    @State private var page: String?
    @State private var pageIndex: Int?
    /// Room for a detail over the trailing side; nil before the first layout. Never the width itself (#1676): each step of a
    /// resize would build the cards again.
    @State private var wide: Bool?
    @State private var closed = PanelClosedDetail()
    /// The card's detail covers a wide board, until it closes.
    @State private var expanded = false

    private var model: PanelTabModel { runner.model }
    private var tab: String { String(describing: model.key.tab) }

    private var placement: PanelDetailPlacement {
        PanelListRules.detailPlacement(wide: wide == true, board: true, pages: layout == .pages, expanded: expanded, geometry: geometry)
    }

    /// The card whose detail shows. None before the first layout: a wide pane would open a sheet first.
    private func shownCard(in board: PanelBoard) -> String? {
        guard wide != nil, let id = selectedCard(in: board)?.id, !closed.hides(id), model.shownDetail(of: id) != nil else { return nil }
        return id
    }

    private var layout: PanelGeometry.BoardLayout {
        #if os(iOS)
        geometry.boardLayout(compact: sizeClass == .compact)
        #else
        geometry.boardLayout(compact: false)
        #endif
    }

    var body: some View {
        if let board = model.board {
            let shown = shownCard(in: board)
            PanelDetailHost(
                placement: placement, shown: shown.map { PanelShownItem(id: $0) }, runner: runner,
                expanded: wide == true ? $expanded : nil, dismiss: dismiss, runPrimary: runPrimary) {
                boardBody(board)
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: shown != nil)
            .onChange(of: shown == nil) { _, gone in if gone { expanded = false } }
            .onGeometryChange(for: Bool?.self) { [geometry] proxy in
                proxy.size.width > 0 ? PanelListRules.isWide(proxy.size.width, board: true, geometry: geometry) : nil
            } action: { wide = $0 }
            .onChange(of: model.selection) { closed.selectionChanged(to: model.selection) }
        }
    }

    /// The selection clears, and the board takes the keys. Never `withAnimation` here: see `PanelListView.clear`.
    private func dismiss() {
        focused = true
        model.select([])
    }

    private func boardBody(_ board: PanelBoard) -> some View {
        Group {
            switch layout {
            case .columns: columns(board)
            case .pages: pages(board)
            }
        }
        // Both layouts: an iPad keyboard drives a paged board (Split View) as the Mac drives columns.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        .onChange(of: focusRequest) { focused = true }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in keyPress(press, board: board) }
        .onKeyPress(.return) {
            guard let card = selectedCard(in: board), PanelBoardRules.primaryAction(of: card) != nil else { return .ignored }
            runPrimary(card.id)
            return .handled
        }
        .onKeyPress(.space) {
            guard let card = selectedCard(in: board), PanelBoardRules.hasDetail(card: card) else { return .ignored }
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { closed.toggle(card.id) }
            return .handled
        }
    }

    private func runPrimary(_ id: String) {
        guard let card = model.board?.columns.lazy.flatMap(\.cards).first(where: { $0.id == id }),
              let (action, index) = PanelBoardRules.primaryAction(of: card) else { return }
        runner.perform(action, id: PanelIDs.action(id, index), rows: [id])
    }

    /// One column per page under the column picker.
    private func pages(_ board: PanelBoard) -> some View {
        let shown = PanelBoardPages.page(page, at: pageIndex, in: board)
        return VStack(spacing: 0) {
            pagePicker(board, shown: shown)
                .padding([.horizontal, .top], geometry.boardColumnSpacing)
            ScrollView(.vertical) {
                if let column = board.columns.first(where: { $0.id == shown }) {
                    columnView(column, width: nil)
                        .padding(geometry.boardColumnSpacing)
                        .animation(Motion.toggle(reduceMotion: reduceMotion), value: column)
                }
            }
        }
    }

    @ViewBuilder
    private func pagePicker(_ board: PanelBoard, shown: String?) -> some View {
        let selection = Binding<String?>(
            get: { shown },
            set: { id in
                page = id
                pageIndex = board.columns.firstIndex { $0.id == id }
            })
        let picker = Picker(String(localized: "Column", bundle: #bundle), selection: selection) {
            ForEach(board.columns) { column in
                Text(column.title).tag(Optional(column.id))
            }
        }
        switch PanelBoardPages.picker(columns: board.columns.count) {
        case .segmented: picker.pickerStyle(.segmented).accessibilityIdentifier(PanelIDs.boardPicker)
        case .menu:
            picker.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(PanelIDs.boardPicker)
        }
    }

    /// Columns side by side, scrolling sideways (Mac, iPad).
    private func columns(_ board: PanelBoard) -> some View {
        let shown = shownCard(in: board)
        let trails = shown != nil && placement == .trailing
        return ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: geometry.boardColumnSpacing) {
                ForEach(board.columns) { column in
                    columnView(column, width: geometry.boardColumnWidth)
                }
            }
            .padding(geometry.boardColumnSpacing)
            .modifier(PanelBoardFill())
            .contentShape(.rect)
            .onTapGesture {
                if placement.floats, let shown { runner.closeDetail(shown, dismiss: dismiss) }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: board)
            // Its own accessibility container before the drag/reorder containers, else the first reorderable card
            // takes the whole board's frame (#174).
            .accessibilityElement(children: .contain)
        }
        .modifier(PanelBoardReveal(card: shown.map { PanelCardDragID(tab: tab, card: $0) }, trails: trails))
        // Around the scroll view, never inside it (#1673): inside, SwiftUI updates every built card on each scrolled frame.
        .modifier(PanelBoardDrag(model: model, tab: tab))
    }

    /// `width` nil: the page's full width.
    private func columnView(_ column: PanelColumn, width: CGFloat?) -> some View {
        let count = PanelBoardRules.count(column)
        let payloads = PanelBoardRules.cardIDs(column).map { PanelCardDrag(tab: tab, card: $0) }
        let cards = Dictionary(column.cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: geometry.cardSpacing) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Capsule()
                    .fill(column.tint == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(PanelTint.colors(hex: column.tint).accent))
                    .frame(height: geometry.columnAccentHeight)
                    .accessibilityHidden(true)
                HStack(spacing: Spacing.s) {
                    Text(column.title).font(.headline).lineLimit(1).help(column.title)
                    if column.droppable == false {
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                            .help(String(localized: "Cards can't be moved here", bundle: #bundle))
                            .accessibilityLabel(String(localized: "Locked", bundle: #bundle))
                    }
                    Spacer(minLength: 0)
                    Text(count.text).monospacedDigit()
                        .foregroundStyle(count.over ? AnyShapeStyle(PanelTint.colors(role: .attention, tint: nil).text) : AnyShapeStyle(.secondary))
                }
            }
            .accessibilityElement(children: .combine)
            if column.cards.isEmpty {
                emptyDropArea(column)
            }
            // Lazy (#1654): SwiftUI updates every card built on each scrolled frame.
            LazyVStack(alignment: .leading, spacing: geometry.cardSpacing) {
                cardList(payloads, cards: cards, column: column.id)
            }
        }
        .frame(width: width, alignment: .topLeading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.column(column.id))
    }

    /// Over the payloads themselves: the reorder container matches items by `PanelCardDrag` identity. The ZStack keeps a
    /// card's conditionals out of the reorderable item's root (#860, macOS 27.0 drag-lift trap). Touch: each card lifts
    /// on a long-press and takes drops before it; the column's tail takes them at its end (`reorderable` needs iOS 27).
    @ViewBuilder
    private func cardList(_ payloads: [PanelCardDrag], cards: [String: PanelTile], column: String) -> some View {
        #if os(macOS)
        ForEach(payloads) { payload in
            ZStack { cardView(cards[payload.id.card]) }
        }
        .reorderable(collectionID: column)
        #else
        ForEach(payloads) { payload in
            // Always draggable: one view whether or not the card may move now (`canMove` flips while its move runs);
            // the model refuses a drop of a locked, disabled or moving card (it stays).
            cardView(cards[payload.id.card])
                .draggable(payload)
                .dropDestination(for: PanelCardDrag.self) { items, _ in
                    drop(items, into: column, before: payload.id.card)
                }
        }
        if !payloads.isEmpty {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: geometry.minHitTarget * 2)
                .contentShape(Rectangle())
                .dropDestination(for: PanelCardDrag.self) { items, _ in drop(items, into: column, before: nil) }
                .accessibilityHidden(true)
        }
        #endif
    }

    /// This tab's dropped cards into `column` before `before` (nil: at its end); the model refuses what can't move.
    private func drop(_ items: [PanelCardDrag], into column: String, before: String?) {
        for card in PanelBoardDrop.cards(items, tab: tab) { model.moveCard(card, to: column, before: before) }
    }

    @ViewBuilder private func cardView(_ card: PanelTile?) -> some View {
        if let card {
            PanelTileView(tile: card, style: .card, selected: model.selection.contains(card.id), runner: runner) {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { closed.clicked() }
            }
        }
    }

    private func emptyDropArea(_ column: PanelColumn) -> some View {
        Text(column.emptyText ?? "")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: geometry.minHitTarget * 2)
            .overlay {
                RoundedRectangle(cornerRadius: geometry.cardCornerRadius, style: .continuous)
                    .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .dropDestination(for: PanelCardDrag.self) { items, _ in drop(items, into: column.id, before: nil) }
    }

    private func selectedCard(in board: PanelBoard) -> PanelTile? {
        guard model.selection.count == 1, let id = model.selection.first else { return nil }
        return board.columns.lazy.flatMap(\.cards).first { $0.id == id }
    }

    private func keyPress(_ press: KeyPress, board: PanelBoard) -> KeyPress.Result {
        guard let arrow = PanelArrow(press.key) else { return .ignored }
        if press.modifiers.contains(.option) && press.modifiers.contains(.command) {
            guard let card = selectedCard(in: board), arrow == .left || arrow == .right else { return .ignored }
            model.moveCard(card.id, arrow == .right ? .next : .previous)
            return .handled
        }
        guard let next = PanelBoardRules.next(from: selectedCard(in: board)?.id, arrow, in: board) else { return .ignored }
        closed.arrow(to: next, placement: placement)
        model.select([next])
        return .handled
    }
}

/// The columns at least as large as the scroll view, so its empty space takes clicks (the native scroll view swallows those
/// beside its content). Its cards take their own. Less the scroll bars' room, or it would always scroll.
private struct PanelBoardFill: ViewModifier {
    func body(content: Content) -> some View {
        let bars = ScrollBarRoom.width
        ZStack(alignment: .topLeading) {
            Color.clear
                .containerRelativeFrame([.horizontal, .vertical]) { length, _ in max(0, length - bars) }
                .accessibilityHidden(true)
            content
        }
    }
}

/// Brings the card whose detail opens in sight, scrolling as little as it takes. The scroll view ends where a trailing detail
/// starts, so what the detail covers doesn't count as in sight; its columns still draw behind.
private struct PanelBoardReveal: ViewModifier {
    let card: PanelCardDragID?
    let trails: Bool
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panesResizing) private var panesResizing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            PanelUncoveredLayout(trails: trails, geometry: geometry) {
                content
                    .scrollClipDisabled(trails)
                    // Once the narrower board is laid out: before, the card may count as in sight. Never per step of a
                    // divider's drag (#1676): each would start a scroll.
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in if !panesResizing { reveal(proxy) } }
            }
            // At once: a scroll is measured against the native view's size, and nothing shows the change.
            .transaction(value: trails) { $0.animation = nil }
            .onChange(of: card) { reveal(proxy) }
            .onChange(of: panesResizing) { _, resizing in if !resizing { reveal(proxy) } }
            .clipped()
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard let card else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { proxy.scrollTo(card) }
    }
}

/// A board or a table in what a trailing detail leaves of the pane.
struct PanelUncoveredLayout: Layout {
    let trails: Bool
    let geometry: PanelGeometry

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let covered = trails ? geometry.trailingDetailWidth(in: bounds.width) + 2 * geometry.floatingDetailInset : 0
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(width: max(0, bounds.width - covered), height: bounds.height))
        }
    }
}

/// The board's drag (Mac): one reorder container over every column, cards keyed by `PanelCardDrag`; another tab's card
/// is ignored, and a card that can't move doesn't lift.
private struct PanelBoardDrag: ViewModifier {
    let model: PanelTabModel
    let tab: String

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .reorderContainer(for: PanelCardDrag.self, in: String.self) { difference in
                let before: String? = if case .before(let id) = difference.destination.position, id.tab == tab { id.card } else { nil }
                for source in difference.sources where source.tab == tab {
                    model.moveCard(source.card, to: difference.destination.collectionID, before: before)
                }
            }
            .dragContainer(for: PanelCardDrag.self) { (ids: [PanelCardDragID]) -> [PanelCardDrag] in
                ids.filter { $0.tab == tab && model.canMove(card: $0.card) }
                    .map { PanelCardDrag(tab: $0.tab, card: $0.card) }
            }
        #else
        content
        #endif
    }
}
