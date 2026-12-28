import CoreGraphics
import CoreTransferable
import Foundation
import PercolatorProtocol
import UniformTypeIdentifiers

/// An arrow key, as grid and board keyboard rules take it.
public enum PanelArrow: Sendable { case up, down, left, right }

/// Grid rules (spec "Grid"): how many tiles a row holds at a width, and where an arrow key goes.
public enum PanelGridRules {
    /// Tiles per row of an adaptive grid at `width` (at least 1), as `GridItem(.adaptive(minimum:))` lays them out.
    public static func columns(width: CGFloat, geometry: PanelGeometry) -> Int {
        let slot = geometry.gridTileMinWidth + geometry.gridSpacing
        return max(1, Int(((width + geometry.gridSpacing) / slot).rounded(.down)))
    }

    /// The tile an arrow selects from `id` (nil selection: the first tile); nil at an edge.
    public static func next(from id: String?, _ arrow: PanelArrow, in tiles: [PanelTile], columns: Int) -> String? {
        guard !tiles.isEmpty else { return nil }
        guard let id, let at = tiles.firstIndex(where: { $0.id == id }) else { return tiles.first?.id }
        let step = switch arrow {
        case .left: at % columns == 0 ? 0 : -1
        case .right: (at + 1) % columns == 0 ? 0 : 1
        case .up: -columns
        case .down: columns
        }
        let to = at + step
        guard step != 0, tiles.indices.contains(to) else { return nil }
        return tiles[to].id
    }
}

/// Board rules (spec "Board"): where an arrow key goes, a column's count, a card's words.
public enum PanelBoardRules {
    /// The card an arrow selects from `id` (nil selection: the first card): up/down within its column, left/right to the
    /// nearest column with cards at the same position (or its last card); nil at an edge.
    public static func next(from id: String?, _ arrow: PanelArrow, in board: PanelBoard) -> String? {
        let columns = board.columns
        guard let id, let column = columns.firstIndex(where: { $0.cards.contains { $0.id == id } }),
              let row = columns[column].cards.firstIndex(where: { $0.id == id }) else {
            return columns.lazy.flatMap(\.cards).first?.id
        }
        switch arrow {
        case .up, .down:
            let to = row + (arrow == .down ? 1 : -1)
            return columns[column].cards.indices.contains(to) ? columns[column].cards[to].id : nil
        case .left, .right:
            let others = arrow == .right ? Array(columns[(column + 1)...]) : columns[..<column].reversed()
            guard let target = others.first(where: { !$0.cards.isEmpty }) else { return nil }
            return target.cards[min(row, target.cards.count - 1)].id
        }
    }

    /// The ids a column draws, in order: a repeated one once (its first card), as a lazy stack needs each child's own.
    static func cardIDs(_ column: PanelColumn) -> [String] {
        var seen: Set<String> = []
        return column.cards.map(\.id).filter { seen.insert($0).inserted }
    }

    /// "3", or "3/2" with a limit; `over` when past it (drawn in `attention`).
    public static func count(_ column: PanelColumn) -> (text: String, over: Bool) {
        guard let limit = column.limit else { return ("\(column.cards.count)", false) }
        return ("\(column.cards.count)/\(limit)", column.cards.count > limit)
    }

    /// A tile's or card's accessibility label: title, subtitle, badges, accessories in order.
    public static func label(_ tile: PanelTile, now: Date) -> String {
        var parts = [tile.title]
        if let subtitle = tile.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        parts += (tile.badges ?? []).map(\.text)
        parts += (tile.accessories ?? []).compactMap { PanelText.accessory($0, now: now) }
        return parts.joined(separator: ", ")
    }

    /// The first action a double-click or ↵ runs: the tile's first enabled one.
    public static func primaryAction(of tile: PanelTile) -> (action: PanelAction, index: Int)? {
        guard tile.disabled != true, let actions = tile.actions,
              let index = actions.firstIndex(where: { $0.disabled != true }) else { return nil }
        return (actions[index], index)
    }
}

extension PanelBoardRules {
    /// A card shows a detail: its own, or one asked for on selection. A grid tile never does.
    public static func hasDetail(card: PanelTile) -> Bool { card.detail != nil || card.lazyDetail == true }

    /// A touch tap on a tile or card (spec "Click and tap"): a card with a detail shows it; else the first enabled
    /// action runs, else it is selected; a disabled one does nothing.
    public static func tap(on tile: PanelTile, isCard: Bool) -> PanelRowTap {
        guard tile.disabled != true else { return .none }
        if isCard, hasDetail(card: tile) { return .select }
        if let (_, index) = primaryAction(of: tile) { return .run(index: index) }
        return .select
    }
}

/// The selected card whose detail stays closed (client-only): Space closed it, or an arrow only selected it where a detail
/// takes the board's place. Another selection, or a click on the card itself, opens the detail again.
public struct PanelClosedDetail: Equatable, Sendable {
    public private(set) var card: String?

    public init() {}

    public func hides(_ card: String) -> Bool { self.card == card }

    /// Space on the selected card.
    public mutating func toggle(_ card: String) { self.card = hides(card) ? nil : card }

    /// An arrow is about to select `card`: pushed, its detail would take the board, and its keys, away.
    public mutating func arrow(to card: String, placement: PanelDetailPlacement) { self.card = placement == .pushed ? card : nil }

    public mutating func clicked() { card = nil }

    public mutating func selectionChanged(to selection: Set<String>) {
        if let card, selection != [card] { self.card = nil }
    }
}

/// A board drawn one column per page (touch, compact width; spec "Board" iOS).
public enum PanelBoardPages {
    /// The column picker above the page.
    public enum Picker: Equatable, Sendable { case segmented, menu }

    /// Segmented up to `maxSegments` columns, a menu beyond.
    public static let maxSegments = 4

    public static func picker(columns: Int) -> Picker { columns <= maxSegments ? .segmented : .menu }

    /// The column a page shows after a new board: `current` while the board has it, else the column now at its last
    /// index `at` (the last one past the end), else the first; nil for a board without columns.
    public static func page(_ current: String?, at index: Int?, in board: PanelBoard) -> String? {
        let columns = board.columns
        guard !columns.isEmpty else { return nil }
        if let current, columns.contains(where: { $0.id == current }) { return current }
        guard let index else { return columns[0].id }
        return columns[min(max(index, 0), columns.count - 1)].id
    }
}

/// Drops on a touch board (`draggable`/`dropDestination`, iOS 26).
public enum PanelBoardDrop {
    /// The dropped cards that are this tab's, in order; another panel tab's cards are ignored.
    public static func cards(_ items: [PanelCardDrag], tab: String) -> [String] {
        items.filter { $0.id.tab == tab }.map(\.id.card)
    }
}

extension UTType {
    /// A dragged panel board card (#1421); exported by the Mac and iOS apps (`Info.plist` `UTExportedTypeDeclarations`).
    public static let percolatorPanelCard = UTType(exportedAs: "com.butitworks.percolator.panel-card", conformingTo: .data)
}

/// A dragged board card: its tab and id, so a card dragged from another panel tab never lands as one of this board's.
public struct PanelCardDrag: Codable, Hashable, Identifiable, Sendable, Transferable {
    public let id: PanelCardDragID

    public init(tab: String, card: String) { id = PanelCardDragID(tab: tab, card: card) }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .percolatorPanelCard)
    }
}

/// A dragged card's identity: its panel tab and card id.
public struct PanelCardDragID: Codable, Hashable, Sendable {
    public let tab: String
    public let card: String
}
