import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel board (spec "Board"): columns side by side, scrolling sideways, cards stacked in each. Dragging a card onto a
/// column or between cards moves it (`PanelTabModel.moveCard`: at once, snapped back when the run fails); a locked column
/// or a disabled card refuses. Arrows move the selection, ⌥⌘←/→ move the selected card, ↵ runs its first action; every
/// card has "Move to…" in its menu.
///
/// Drag: one reorder container over every column (`reorderable(collectionID:)` per column), items keyed by
/// `PanelCardDrag` (tab + card), so a card from another panel tab is ignored. An empty column's drop area takes drops
/// itself (it has no item to land before).
struct PanelBoardView: View {
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A click on a tile or card takes keyboard focus, so arrows and ↵ act on what it selected.
    @FocusState private var focused: Bool

    private var model: PanelTabModel { runner.model }
    private var tab: String { String(describing: model.key.tab) }

    var body: some View {
        if let board = model.board {
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: geometry.boardColumnSpacing) {
                    ForEach(board.columns) { column in
                        columnView(column)
                    }
                }
                .padding(geometry.boardColumnSpacing)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: board)
                // Its own accessibility container before the drag/reorder containers, else the first reorderable card
                // takes the whole board's frame (#174).
                .accessibilityElement(children: .contain)
                .modifier(PanelBoardDrag(model: model, tab: tab))
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .simultaneousGesture(TapGesture().onEnded { focused = true })
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in keyPress(press, board: board) }
            .onKeyPress(.return) {
                guard let card = selectedCard(in: board), let (action, index) = PanelBoardRules.primaryAction(of: card) else { return .ignored }
                runner.perform(action, id: PanelIDs.action(card.id, index), rows: [card.id])
                return .handled
            }
        }
    }

    private func columnView(_ column: PanelColumn) -> some View {
        let count = PanelBoardRules.count(column)
        let payloads = column.cards.map { PanelCardDrag(tab: tab, card: $0.id) }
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
            cardList(payloads, cards: cards, column: column.id)
        }
        .frame(width: geometry.boardColumnWidth, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.column(column.id))
    }

    /// Over the payloads themselves: the reorder container matches items by `PanelCardDrag` identity. The ZStack keeps a
    /// card's conditionals out of the reorderable item's root (#860, macOS 27.0 drag-lift trap). iOS (#1423) moves by
    /// "Move to…" until its board drag lands.
    @ViewBuilder
    private func cardList(_ payloads: [PanelCardDrag], cards: [String: PanelTile], column: String) -> some View {
        let list = ForEach(payloads) { payload in
            ZStack { cardView(cards[payload.id.card]) }
        }
        #if os(macOS)
        list.reorderable(collectionID: column)
        #else
        list
        #endif
    }

    @ViewBuilder private func cardView(_ card: PanelTile?) -> some View {
        if let card {
            PanelTileView(tile: card, style: .card, selected: model.selection.contains(card.id), runner: runner)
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
            .dropDestination(for: PanelCardDrag.self) { items, _ in
                for item in items where item.id.tab == tab { model.moveCard(item.id.card, to: column.id) }
            }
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
        model.select([next])
        return .handled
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
