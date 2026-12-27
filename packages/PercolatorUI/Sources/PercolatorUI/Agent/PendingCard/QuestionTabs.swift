import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The question card's tabs (#939): one per question (its header, else "Question N"), ✓ once answered. Never wraps or
/// collapses: past the column the strip scrolls sideways with edge fades and keeps the current tab in view
/// (`QuestionTabStrip`). They sit on the needs-you band under its pill (#1442): the card's header.
struct QuestionTabs: View {
    let questions: [UserQuestion]
    let current: Int
    let isAnswered: (Int) -> Bool
    let isSkipped: (Int) -> Bool
    let choose: (Int) -> Void

    @State private var widths: [Int: Double] = [:]
    @State private var viewport = 0.0
    @State private var offset = 0.0
    @State private var position = ScrollPosition(x: 0)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptStyle) private var style

    private static let spacing = 6.0
    /// How far the strip's clip reaches below the tabs, so the current tab's fill covers the band's hairline in full
    /// instead of leaving a sliver of it at a fractional edge.
    static let overhang = 2.0

    var body: some View {
        strip
            .padding(.top, style.requestCard.card.padding)
        .background(alignment: .bottom) {
            Color.primary.opacity(style.card.bandOpacity).overlay(alignment: .bottom) { PendingCardHairline() }
        }
    }

    private var strip: some View {
        let tabWidths = questions.indices.map { widths[$0] ?? 0 }
        let content = QuestionTabStrip.contentWidth(widths: tabWidths, spacing: Self.spacing)
        let fades = QuestionTabStrip.fades(offset: offset, contentWidth: content, viewport: viewport)
        return ScrollView(.horizontal) {
            HStack(alignment: .bottom, spacing: Self.spacing) {
                ForEach(questions.indices, id: \.self) { index in
                    tab(index)
                        .onGeometryChange(for: Double.self) { $0.size.width } action: { widths[index] = $0 }
                }
            }
            .padding(.bottom, Self.overhang)
        }
        .scrollIndicators(.never)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Double.self) { $0.contentOffset.x } action: { _, new in offset = new }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { viewport = $0 }
        .mask(fadeMask(fades))
        .padding(.bottom, -Self.overhang)
        .padding(.horizontal, style.requestCard.card.padding)
        .onChange(of: current) { _, page in reveal(page) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question-tabs")
    }

    private func tab(_ index: Int) -> some View {
        let selected = index == current
        let answered = isAnswered(index)
        let skipped = isSkipped(index)
        return Button { choose(index) } label: {
            HStack(spacing: Spacing.s) {
                if answered {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.statusSuccess)
                } else if skipped {
                    Image(systemName: "arrow.uturn.forward").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "\(index + 1)").font(.system(size: 10)).monospacedDigit()
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(style.requestCard.controlBorderOpacity), lineWidth: 1.25))
                }
                Text(verbatim: Self.title(questions[index], index: index)).lineLimit(1).fixedSize()
            }
            .font(TranscriptType.metadata.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 10)
            .padding(.top, 5)
            .padding(.bottom, 7)
            .background {
                if selected {
                    OpenBottomTab(cornerRadius: style.requestCard.controlCornerRadius, overhang: Self.overhang).fill(.background)
                    OpenBottomTab(cornerRadius: style.requestCard.controlCornerRadius).stroke(Color.primary.opacity(style.requestCard.card.hairlineOpacity))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(answered ? Text("Answered", bundle: .module)
            : skipped ? Text("Skipped", bundle: .module) : Text(verbatim: ""))
        .accessibilityIdentifier("question-tab-\(index)")
    }

    static func title(_ question: UserQuestion, index: Int) -> String {
        if let header = question.header, !header.isEmpty { return header }
        return String(localized: "Question \(index + 1)", bundle: .module)
    }

    private func reveal(_ page: Int) {
        let widths = questions.indices.map { self.widths[$0] ?? 0 }
        let target = QuestionTabStrip.offset(current: page, widths: widths, spacing: Self.spacing,
                                             viewport: viewport, offset: offset)
        guard abs(target - offset) > 0.5 else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { position.scrollTo(x: target) }
    }

    private func fadeMask(_ fades: QuestionTabStrip.Fades) -> some View {
        let edge = QuestionTabStrip.fadeWidth
        return HStack(spacing: 0) {
            LinearGradient(colors: [fades.leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: edge)
            Color.black
            LinearGradient(colors: [.black, fades.trailing ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: edge)
        }
    }
}

/// The current tab's outline: rounded top, open bottom, so it opens into the header below.
/// `overhang` runs the sides below the tab (the fill covers the band's hairline; the stroke uses 0 so no sticks show).
private struct OpenBottomTab: Shape {
    let cornerRadius: CGFloat
    var overhang = 0.0

    func path(in bounds: CGRect) -> Path {
        // A stroke straddles its path: inset half the hairline so the scroll view's clip doesn't eat the top edge.
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(cornerRadius, rect.height / 2, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: bounds.maxY + overhang))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + radius, y: rect.minY), radius: radius)
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + radius), radius: radius)
        path.addLine(to: CGPoint(x: rect.maxX, y: bounds.maxY + overhang))
        return path
    }
}
