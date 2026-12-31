import SwiftUI

/// Every size a panel renderer draws with (ADR 0050): `.mac` for pointer, `.touch` for iPhone and iPad. Renderers read
/// `\.panelGeometry`, never a literal. Spec, per component: `docs/internals/panels.md`.
public struct PanelGeometry: Equatable, Sendable {
    /// How a row's own actions show.
    public enum RowActions: Equatable, Sendable {
        /// The context menu only (#1488); double-click or ↵ runs the first.
        case menu
        /// Trailing swipe (first action full-swipe unless destructive) plus the context menu.
        case swipe
    }

    /// How a board lays out its columns.
    public enum BoardLayout: Equatable, Sendable {
        /// Side by side at `boardColumnWidth`, scrolling sideways.
        case columns
        /// One column per page at compact width (iPhone), a column picker on top; columns at regular width (iPad).
        /// Moving a card is a long-press drag or "Move to…".
        case pages
    }

    /// How a list row arranges its parts (`rowLayout(width:)`).
    public enum RowLayout: Equatable, Sendable {
        /// Icon, title over subtitle and badges, accessories trailing both lines.
        case inline
        /// Title on the first line (a date accessory trailing it), then subtitle and badges with the other accessories
        /// trailing, then the body: a narrow row never squeezes its title.
        case stacked
    }

    /// A table column's width by the program's hint.
    public struct ColumnWidths: Equatable, Sendable {
        public var small: CGFloat
        public var medium: CGFloat
        public var large: CGFloat
    }

    /// 0 = the row's own height.
    public var rowMinHeight: CGFloat
    /// The least row width that keeps a row on one line; narrower rows stack.
    public var inlineRowMinWidth: CGFloat
    public var rowHorizontalPadding: CGFloat
    public var rowVerticalPadding: CGFloat
    /// A row or card icon's square slot (the symbol centres in it at the body font). Mac: the transcript's mark slot
    /// (`BaseTokens.markSlot`); touch: larger for a finger.
    public var iconSlot: CGFloat
    /// Between a row's columns: icon, text, badges, accessories.
    public var rowSpacing: CGFloat
    public var badgeHorizontalPadding: CGFloat
    public var badgeVerticalPadding: CGFloat
    /// The least a row's subtitle shortens to before a badge folds (its own width when shorter).
    public var subtitleMinWidth: CGFloat = 80
    /// Badges a tile or card draws before a "+N" badge takes the rest (a row's fold by width: `PanelListRules.badgesShown`).
    public var maxBadges: Int
    /// The widest a text accessory draws before it truncates; the other kinds always draw whole.
    public var accessoryTextMaxWidth: CGFloat
    public var rowActions: RowActions
    public var sectionHeaderTopPadding: CGFloat
    public var toolbarSpacing: CGFloat
    /// The toolbar search field's width range (it takes what the bar leaves, within these).
    public var searchMinWidth: CGFloat
    public var searchMaxWidth: CGFloat
    /// The least a prominent toolbar picker's title is cut to before the search folds (#1656).
    public var pickerMinWidth: CGFloat = 100
    public var toolbarPadding: CGFloat
    public var detailPadding: CGFloat
    /// Width from which a list shows the selected detail beside it, rather than in a sheet (touch) or a covering card (Mac).
    public var listSplitMinWidth: CGFloat
    /// The same for a board, whose detail floats over its trailing side: narrower, as it takes no room while none shows.
    public var detailSplitMinWidth: CGFloat
    public var gridTileMinWidth: CGFloat
    public var gridSpacing: CGFloat
    public var tileCornerRadius: CGFloat
    public var boardLayout: BoardLayout
    public var boardColumnWidth: CGFloat
    public var boardColumnSpacing: CGFloat
    /// A floating detail card (#1587): between it and the content's edges, and its corners.
    public var floatingDetailInset: CGFloat = Spacing.m
    public var floatingDetailRadius: CGFloat = 18
    public var cardSpacing: CGFloat
    public var cardPadding: CGFloat
    /// `BaseTokens.cardCornerRadius` on both, the transcript cards' radius.
    public var cardCornerRadius: CGFloat
    /// A board column's tinted bar above its title.
    public var columnAccentHeight: CGFloat
    /// A form field's error border (#1420): its corner radius, matching the platform's text field.
    public var fieldCornerRadius: CGFloat
    /// The widest a form draws (wider panes leave the rest empty).
    public var formMaxWidth: CGFloat
    /// The least width and height of anything tappable (touch: 44 pt).
    public var minHitTarget: CGFloat
    /// One level of a nested row's indent (#1436); the system outline indent.
    public var outlineIndent: CGFloat = 16
    /// A nested list's disclosure column: the chevron's slot before the check and icon.
    public var disclosureSlot: CGFloat = 12
    /// A pane narrower than this draws a table as rows (#1567); 0 = never.
    public var tableMinWidth: CGFloat = 0
    /// The least the title's column shrinks to by itself before the others scroll sideways, and the least a person makes it.
    public var tableTitleMinWidth: CGFloat = 220
    public var tableTitleLeastWidth: CGFloat = 100
    /// From the table's edges to its rows' content: the native list's own inset, which the headings and the held title match.
    public var tableInset: CGFloat = Spacing.xl
    public var tableHeaderHeight: CGFloat = 28
    /// On both sides of a cell's content.
    public var tableCellPadding: CGFloat = Spacing.m
    public var tableColumnWidths = ColumnWidths(small: 84, medium: 140, large: 220)
    public var tableColumnMinWidth: CGFloat = 44
    public var tableColumnMaxWidth: CGFloat = 800
    /// About a heading's character, for a column's own width.
    public var tableHeadingCharacterWidth: CGFloat = 7
    /// A heading's sort arrow and its place.
    public var tableSortSlot: CGFloat = 22
    /// The strip at a heading's end that resizes its column.
    public var tableEdgeWidth: CGFloat = 9
    /// Headings drag: they move, and their edges resize. Touch only shows and hides columns.
    public var tableHeadingsDrag = true

    public static let mac = PanelGeometry(
        rowMinHeight: 0, inlineRowMinWidth: 420, rowHorizontalPadding: Spacing.l, rowVerticalPadding: Spacing.s,
        iconSlot: BaseTokens.markSlot,
        rowSpacing: Spacing.m, badgeHorizontalPadding: Spacing.s, badgeVerticalPadding: Spacing.xxs, maxBadges: 3,
        accessoryTextMaxWidth: 140, rowActions: .menu, sectionHeaderTopPadding: Spacing.m, toolbarSpacing: Spacing.m, searchMinWidth: 140, searchMaxWidth: 280,
        toolbarPadding: Spacing.m,
        detailPadding: Spacing.xl, listSplitMinWidth: 900, detailSplitMinWidth: 720, gridTileMinWidth: 180, gridSpacing: Spacing.l,
        tileCornerRadius: 10, boardLayout: .columns, boardColumnWidth: 280, boardColumnSpacing: Spacing.l,
        cardSpacing: Spacing.m, cardPadding: Spacing.m, cardCornerRadius: BaseTokens.cardCornerRadius, columnAccentHeight: 3,
        fieldCornerRadius: 5, formMaxWidth: ContentWidth.statePanel * 2, minHitTarget: 0
    )

    public static let touch = PanelGeometry(
        rowMinHeight: 44, inlineRowMinWidth: 560, rowHorizontalPadding: Spacing.xl, rowVerticalPadding: Spacing.m, iconSlot: 28,
        rowSpacing: Spacing.l, badgeHorizontalPadding: Spacing.s, badgeVerticalPadding: Spacing.xxs, maxBadges: 2,
        accessoryTextMaxWidth: 140, rowActions: .swipe, sectionHeaderTopPadding: Spacing.xl, toolbarSpacing: Spacing.m, searchMinWidth: 160, searchMaxWidth: .infinity,
        toolbarPadding: Spacing.xl,
        detailPadding: Spacing.xl, listSplitMinWidth: 700, detailSplitMinWidth: 700, gridTileMinWidth: 160, gridSpacing: Spacing.l,
        tileCornerRadius: 12, boardLayout: .pages, boardColumnWidth: 300, boardColumnSpacing: Spacing.l,
        cardSpacing: Spacing.m, cardPadding: Spacing.l, cardCornerRadius: BaseTokens.cardCornerRadius, columnAccentHeight: 3,
        fieldCornerRadius: 10, formMaxWidth: .infinity, minHitTarget: 44, outlineIndent: 20, disclosureSlot: 16,
        tableMinWidth: 560, tableHeaderHeight: 36, tableColumnWidths: ColumnWidths(small: 100, medium: 164, large: 250),
        tableHeadingCharacterWidth: 8.5, tableHeadingsDrag: false
    )

    /// How a board lays out at a compact (iPhone, narrow iPad pane) or regular width.
    /// `.pages` geometry pages only at compact width; regular width draws columns.
    public func boardLayout(compact: Bool) -> BoardLayout {
        boardLayout == .pages && !compact ? .columns : boardLayout
    }

    /// The layout of a row `width` points wide.
    public func rowLayout(width: CGFloat) -> RowLayout { width >= inlineRowMinWidth ? .inline : .stacked }

    /// A list's width beside its detail (#1587), in `width` points.
    public func splitListWidth(in width: CGFloat) -> CGFloat { min(max(width * 0.4, 320), 480) }

    /// A trailing detail card's width over a board `width` points wide: past its text's widest it would only be empty.
    public func trailingDetailWidth(in width: CGFloat) -> CGFloat { min(width * 0.6, ContentWidth.statePanel * 2) }

    /// The badges a tile or card draws and the count the trailing "+N" badge shows (0 = none).
    public func visibleBadges(_ count: Int) -> (shown: Int, overflow: Int) {
        guard count > maxBadges else { return (count, 0) }
        return (maxBadges - 1, count - maxBadges + 1)
    }
}

extension EnvironmentValues {
    @Entry public var panelGeometry: PanelGeometry = .mac
}
