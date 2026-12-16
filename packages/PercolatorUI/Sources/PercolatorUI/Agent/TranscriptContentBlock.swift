import SwiftUI

/// The content block archetype hosted (#1443), the SwiftUI twin of the drawn `ContentBlockFrame`, from
/// `\.transcriptStyle.contentBlock`: the code fill (`SyntaxPalette.fill`), content clipped to the block radius, a
/// hairline over it.
struct TranscriptContentBlock: ViewModifier {
    @Environment(\.transcriptStyle) private var style

    func body(content: Content) -> some View {
        let block = style.contentBlock
        let shape = RoundedRectangle(cornerRadius: block.cornerRadius)
        content
            .background(SyntaxPalette.fill.color, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(block.hairlineOpacity)))
    }
}

extension View {
    /// This view in a transcript content block frame: code, diff, table, tool output, raw JSON.
    func transcriptContentBlock() -> some View { modifier(TranscriptContentBlock()) }
}
