import SwiftUI

/// THE line archetype in SwiftUI (#1440), the twin of the drawn `LineGeometry`: a mark in the style's slot, the
/// style's gap, then the line's text and trailing items (`\.transcriptStyle.line`).
struct LineStack<Mark: View, Content: View>: View {
    var alignment: VerticalAlignment = .center
    @ViewBuilder let mark: Mark
    @ViewBuilder let content: Content
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        HStack(alignment: alignment, spacing: style.line.gap) {
            mark
            content
        }
    }
}

/// Any glyph view (the activity bubbles) at the line's glyph size, centred in its mark slot.
struct LineGlyph<Glyph: View>: View {
    @ViewBuilder let glyph: Glyph
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        glyph
            .frame(width: style.line.glyphSize, height: style.line.glyphSize)
            .frame(width: style.line.markSlot, height: style.line.markSlot)
            .accessibilityHidden(true)
    }
}

/// A line's symbol mark, unframed at the glyph size in the slot (`LineGeometry.mark`'s twin).
struct RowIcon: View {
    let symbol: String
    var style = AnyShapeStyle(.secondary)
    @Environment(\.transcriptStyle) private var transcriptStyle

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: transcriptStyle.line.glyphSize)).foregroundStyle(style)
            .frame(width: transcriptStyle.line.markSlot, height: transcriptStyle.line.markSlot)
            .accessibilityHidden(true)
    }
}
