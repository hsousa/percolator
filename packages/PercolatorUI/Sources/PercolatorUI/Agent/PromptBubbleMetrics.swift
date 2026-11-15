/// The prompt bubble's geometry, shared by `PromptBlock` (the view) and `RowHeightEstimator` (its height guess), so the
/// two agree. Points.
enum PromptBubbleMetrics {
    /// The bubble's widest, as a fraction of the row's content width; it hugs shorter text.
    static let widthFraction = 0.85
    /// Between the text and the bubble's left and right edges, each side.
    static let horizontalPadding = 14.0
    /// Between the text and the bubble's top and bottom edges, each side.
    static let verticalPadding = 10.0
    static let cornerRadius = 10.0
    /// A collapsed long prompt shows this much of its text; longer text gets the Show more toggle.
    static let clampHeight = 220.0
    /// The fade over the bottom of a clamped prompt's text.
    static let fadeHeight = 32.0
    /// The Show more / Show less row under the text, its spacing included.
    static let toggleHeight = 24.0
    /// The attachment row above the bubble (thumbnails and file chips, one row however many) and the gap to the bubble.
    static let attachmentRowHeight = 56.0
    static let attachmentRowSpacing = 6.0
}
