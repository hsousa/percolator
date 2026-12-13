import Foundation

/// What a renderer shows, engine-neutral (#336): the visible grid, its cells' attributes, the cursor and the modes a
/// program set. The conformance fixtures assert on it so every renderer (Mac, iOS) runs the same cases.
public struct TerminalScreenState: Equatable, Sendable {
    public struct Position: Hashable, Sendable {
        public var col: Int
        public var row: Int
        public init(col: Int, row: Int) {
            self.col = col
            self.row = row
        }
    }

    public enum CellColor: Hashable, Sendable {
        /// The theme's foreground (a foreground) or background (a background).
        case standard
        /// The other default: the theme's background used as a foreground, or the reverse.
        case standardInverted
        case indexed(UInt8)
        case rgb(red: UInt8, green: UInt8, blue: UInt8)
    }

    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1 << 0)
        public static let dim = Style(rawValue: 1 << 1)
        public static let italic = Style(rawValue: 1 << 2)
        public static let underline = Style(rawValue: 1 << 3)
        public static let inverse = Style(rawValue: 1 << 4)
        public static let invisible = Style(rawValue: 1 << 5)
        public static let blink = Style(rawValue: 1 << 6)
        public static let crossedOut = Style(rawValue: 1 << 7)
    }

    public struct Cell: Hashable, Sendable {
        /// The grapheme drawn here ("" for an empty cell or the right half of a wide character).
        public var text: String
        /// Columns the grapheme takes: 1, 2 (wide), 0 (the continuation of a wide character).
        public var width: Int
        public var style: Style
        public var foreground: CellColor
        public var background: CellColor

        public init(text: String, width: Int = 1, style: Style = [], foreground: CellColor = .standard, background: CellColor = .standard) {
            self.text = text
            self.width = width
            self.style = style
            self.foreground = foreground
            self.background = background
        }
    }

    public enum MouseReporting: Hashable, Sendable {
        case off
        case clicks
        case pressAndRelease
        case drag
        case anyMotion
    }

    public struct Modes: Hashable, Sendable {
        public var alternateScreen = false
        /// DECCKM: arrow keys send `ESC O x`.
        public var applicationCursor = false
        public var bracketedPaste = false
        public var mouseReporting = MouseReporting.off
        /// Kitty keyboard protocol flags in force (`CSI > n u`), 0 = legacy keys.
        public var kittyKeyboardFlags = 0
        /// The program asked for colour-scheme updates (`CSI ? 2031 h`).
        public var colorSchemeUpdates = false

        public init() {}
    }

    public var cols: Int
    public var rows: Int
    /// `rows` rows of `cols` cells, top to bottom.
    public var cells: [[Cell]]
    public var cursor: Position
    public var modes: Modes

    public init(cols: Int, rows: Int, cells: [[Cell]], cursor: Position, modes: Modes) {
        self.cols = cols
        self.rows = rows
        self.cells = cells
        self.cursor = cursor
        self.modes = modes
    }

    /// The empty screen of a renderer with no grid yet.
    public static let empty = TerminalScreenState(cols: 0, rows: 0, cells: [], cursor: Position(col: 0, row: 0), modes: Modes())

    /// Each row's text, trailing blanks trimmed (wide characters once, their continuation cells skipped).
    public var lines: [String] {
        cells.map { row in
            var line = ""
            for cell in row where cell.width != 0 { line += cell.text.isEmpty ? " " : cell.text }
            while line.last == " " { line.removeLast() }
            return line
        }
    }

    public func cell(col: Int, row: Int) -> Cell? {
        guard cells.indices.contains(row), cells[row].indices.contains(col) else { return nil }
        return cells[row][col]
    }
}
