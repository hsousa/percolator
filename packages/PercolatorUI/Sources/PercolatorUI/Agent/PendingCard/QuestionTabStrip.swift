import Foundation

/// The question card's tab strip (#939): one tab per question, never wrapped or collapsed; when they don't fit it
/// scrolls sideways with edge fades, keeping the current tab in view (Next and a tab click scroll it).
enum QuestionTabStrip {
    /// How wide each edge fade is; a tab under one counts as hidden.
    static let fadeWidth = 24.0

    struct Fades: Equatable {
        let leading: Bool
        let trailing: Bool
    }

    static func contentWidth(widths: [Double], spacing: Double) -> Double {
        widths.reduce(0, +) + spacing * Double(max(widths.count - 1, 0))
    }

    /// The strip's offset with `current` in view: kept while the tab shows clear of the fades, else the tab centred,
    /// clamped to the strip's ends.
    static func offset(current: Int, widths: [Double], spacing: Double, viewport: Double, offset: Double) -> Double {
        let content = contentWidth(widths: widths, spacing: spacing)
        let maxOffset = max(content - viewport, 0)
        guard maxOffset > 0, widths.indices.contains(current) else { return 0 }
        let start = widths[..<current].reduce(0, +) + spacing * Double(current)
        let end = start + widths[current]
        let leadingEdge = offset > 0 ? fadeWidth : 0
        let trailingEdge = offset < maxOffset ? fadeWidth : 0
        if start >= offset + leadingEdge, end <= offset + viewport - trailingEdge { return min(max(offset, 0), maxOffset) }
        return min(max(start - (viewport - widths[current]) / 2, 0), maxOffset)
    }

    /// A fade on each edge that hides tabs.
    static func fades(offset: Double, contentWidth: Double, viewport: Double) -> Fades {
        Fades(leading: offset > 0.5, trailing: offset + viewport < contentWidth - 0.5)
    }
}
