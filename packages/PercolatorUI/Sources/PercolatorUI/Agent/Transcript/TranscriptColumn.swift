import Foundation

/// The transcript's column (ADR 0014): the width rows lay out at in a table column, the room under a reply for its
/// action strip, and the height a row takes before its first layout lands.
enum TranscriptColumn {
    /// Horizontal padding a row's content loses inside the conversation column: `Spacing.xxl` each side.
    static let horizontalPadding = 48.0
    static let minimumWidth = 120.0
    /// Stands in for a width that is NaN or infinite.
    static let defaultWidth = 700.0
    /// A row never laid out yet (a cold agent's row, its layout on its way): one line of body text between the standard
    /// insets. Rows lay out bottom-first and land within a frame or two; the pinned bottom or the reading position is
    /// kept as they do.
    static let placeholderHeight = 2 * TranscriptRowInsets.standard + 20

    /// The width a row's content wraps at in a column `width` wide: capped at the conversation column, its padding
    /// inside it.
    static func contentWidth(forColumn width: Double) -> Double {
        let usable = min(width.isFinite ? width : defaultWidth, Double(ContentWidth.conversation))
        return max(usable - horizontalPadding, minimumWidth)
    }

    /// The action strip under a top-level prompt or reply: macOS only (elsewhere the actions are a context menu).
    static var messageStrip: Double {
        #if os(macOS)
        MessageActions.stripHeight
        #else
        0
        #endif
    }
}
