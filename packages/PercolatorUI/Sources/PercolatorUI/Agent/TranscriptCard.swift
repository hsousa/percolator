import SwiftUI

/// The card archetype hosted (#1441), the SwiftUI twin of the drawn `CardFrame`, from `\.transcriptStyle.card`: an
/// Outlined frame (no fill, hairline at the card radius), the header on the band when there is one, header and content
/// each inset by the card padding. Content rows are lines (`LineStack`).
struct TranscriptCard<Header: View, Content: View>: View {
    private let header: Header?
    private let content: Content?
    @Environment(\.transcriptStyle) private var style

    /// A card with a header (on the band) over `content`; nil content: the card is its header (collapsed).
    init(@ViewBuilder header: () -> Header, content: Content?) {
        self.header = header()
        self.content = content
    }

    var body: some View {
        let card = style.card
        let shape = RoundedRectangle(cornerRadius: card.cornerRadius)
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                header
                    .padding(card.padding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(card.bandOpacity))
            }
            if let content {
                content
                    .padding(card.padding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(card.hairlineOpacity)))
    }
}

extension TranscriptCard where Header == EmptyView {
    /// A card without a header: `content` alone in the frame.
    init(@ViewBuilder content: () -> Content) {
        header = nil
        self.content = content()
    }
}

/// A card that hugs its rows (`CardFrame.hugging`): at least the card's min width, wider when the words need it, at
/// most its max, never wider than the row (then the words truncate).
struct TranscriptCardHuggingWidth: ViewModifier {
    @Environment(\.transcriptStyle) private var style

    func body(content: Content) -> some View {
        ViewThatFits(in: .horizontal) {
            content.frame(minWidth: style.card.minWidth, maxWidth: style.card.maxWidth, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
