import PercolatorProtocol
import SwiftUI

/// `LandingCardLayout`'s SwiftUI twin.
struct LandingCardView: View {
    let card: LandingCard
    let landing: LandingSummary
    @Environment(\.openLanding) private var openLanding
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        TranscriptCard(header: { header }, content: details)
            .font(TranscriptType.prose)
            .modifier(TranscriptCardHuggingWidth())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: card.accessibilityLabel))
            .accessibilityIdentifier("landing-card-\(card.kind.rawValue)")
    }

    private var header: some View {
        LineStack {
            RowIcon(symbol: card.symbol, style: AnyShapeStyle(card.kind == .landed ? Color.statusSuccess : Color.statusWaiting))
        } content: {
            HStack {
                Text(verbatim: card.title).fontWeight(.semibold)
                Spacer(minLength: Spacing.m)
                Text(verbatim: card.commit).font(TranscriptType.metadata.monospaced()).foregroundStyle(.secondary)
            }
        }
    }

    private var details: some View {
        LineStack {
            Color.clear.frame(width: style.line.markSlot, height: 0)
        } content: {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                ForEach(card.lines.indices, id: \.self) { index in
                    let line = card.lines[index]
                    Text(verbatim: line.text)
                        .font(line.role == .main ? TranscriptType.prose : TranscriptType.metadata)
                        .foregroundStyle(line.role == .main ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if card.hasDetails, let openLanding {
                    Button { openLanding(landing) } label: { Text("Details", bundle: .module) }
                        .accessibilityIdentifier("landing-details")
                }
            }
        }
    }
}
