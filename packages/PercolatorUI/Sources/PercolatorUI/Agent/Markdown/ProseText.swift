import Foundation
import Synchronization
import SwiftUI

/// Marks an inline code run inside a prose `Text` (`Text` custom attributes can't ride an `AttributedString`).
struct InlineCodeChip: TextAttribute {}

/// Marks a link run inside a prose `Text`, with its destination (the hover tooltip, #535).
struct LinkRun: TextAttribute {
    let url: URL
}

extension AgentMarkdown {
    /// A stretch of a prose run with one styling: the `Text` is built from these.
    struct Part {
        var text: AttributedString
        var code: Bool
        var link: URL?
        var heading: Int?
        var gap: ProseGap?
    }

    static func parts(of prose: AttributedString) -> [Part] {
        prose.runs[InlineCodeKey.self, HeadingKey.self, GapKey.self, AttributeScopes.FoundationAttributes.LinkAttribute.self]
            .map { code, heading, gap, link, range in
                Part(text: AttributedString(prose[range]), code: code == true, link: link, heading: heading, gap: gap)
            }
    }

    /// One `Text` for a prose run at `bodySize` (#660): code parts monospaced a point smaller, primary and tagged
    /// `InlineCodeChip`; link parts tagged `LinkRun`; heading parts sized and semibold; gap lines sized for their gap.
    /// The rest takes the font around it (`TranscriptType.prose` in `ProseText`).
    @MainActor static func text(_ prose: AttributedString, bodySize: Double = TranscriptType.defaultBodySize) -> SwiftUI.Text {
        joined(parts(of: prose).map { part in
            var text = SwiftUI.Text(part.text)
            if let gap = part.gap { return text.font(.system(size: TranscriptType.gapFontSize(gap, bodySize: bodySize))) }
            let heading = part.heading.map { TranscriptType.headingSize(level: $0, bodySize: bodySize) }
            if part.code {
                let size = heading ?? TranscriptType.inlineCodeSize(bodySize: bodySize)
                text = text.font(.system(size: size, weight: heading == nil ? .regular : .semibold, design: .monospaced))
                    .foregroundStyle(.primary).customAttribute(InlineCodeChip())
            } else if let heading {
                text = text.font(.system(size: heading, weight: .semibold))
            }
            if let link = part.link { text = text.customAttribute(LinkRun(url: link)) }
            return text
        })
    }

    /// Most `Text`s one interpolation joins: past a few hundred the whole `Text` lays out as one empty line.
    static let maxInterpolatedTexts = 64

    /// `texts` as one `Text`, nesting interpolations of at most `maxInterpolatedTexts` each.
    @MainActor static func joined(_ texts: [SwiftUI.Text]) -> SwiftUI.Text {
        if texts.count == 1 { return texts[0] }
        guard texts.count <= maxInterpolatedTexts else {
            let chunks = stride(from: 0, to: texts.count, by: maxInterpolatedTexts).map {
                joined(Array(texts[$0 ..< min($0 + maxInterpolatedTexts, texts.count)]))
            }
            return joined(chunks)
        }
        var interpolation = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: texts.count)
        for text in texts { interpolation.appendInterpolation(text) }
        return SwiftUI.Text(LocalizedStringKey(stringInterpolation: interpolation))
    }
}

/// Inline code chips on one laid-out line.
enum ChipRects {
    /// 1 pt above and below the run's typographic box.
    static let verticalPadding = 1.0
    static let cornerRadius = 4.0
    static let opacity = 0.06

    /// A drawn chip's corners (`CGPath(roundedRect:)` requires at most half its width and height).
    static func drawnCornerRadius(_ chip: CGRect) -> Double {
        max(0, min(cornerRadius, chip.width / 2, chip.height / 2))
    }

    /// One rect per code span from a line's runs (`(bounds, isChip)` in order): consecutive chip runs are one span
    /// (its no-break-space padding falls back to another font, so a span is several runs).
    static func merge(_ runs: [(CGRect, Bool)]) -> [CGRect] {
        var chips: [CGRect] = []
        var current: CGRect?
        for (rect, chip) in runs {
            if chip {
                current = current.map { $0.union(rect) } ?? rect
            } else if let done = current {
                chips.append(done)
                current = nil
            }
        }
        if let current { chips.append(current) }
        return chips.map { $0.insetBy(dx: 0, dy: -verticalPadding) }
    }
}

/// A link run as drawn: its bounds in the `Text`'s coordinates and its destination.
struct DrawnLink: Equatable, Sendable {
    var rect: CGRect
    var url: URL
}

/// Where the last draw put a prose `Text`'s link runs. Written while drawing, read on hover: a plain box, never
/// observed, so a draw invalidates nothing.
final class LinkRectBox: Sendable {
    private let stored = Mutex<[DrawnLink]>([])
    var links: [DrawnLink] {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

/// Draws a prose `Text`: a rounded chip behind each inline code span, then the glyphs; records link run bounds.
/// Drawing only: no geometry readers, preferences or layout keys, so nothing feeds back into the cell's layout.
struct ProseRenderer: TextRenderer {
    let links: LinkRectBox?

    func draw(layout: SwiftUI.Text.Layout, in context: inout GraphicsContext) {
        var drawn: [DrawnLink] = []
        for line in layout {
            let runs = line.map { ($0.typographicBounds.rect, $0[InlineCodeChip.self] != nil) }
            for chip in ChipRects.merge(runs) {
                context.fill(
                    Path(roundedRect: chip, cornerRadius: ChipRects.cornerRadius, style: .continuous),
                    with: .color(.primary.opacity(ChipRects.opacity))
                )
            }
            for run in line {
                if let link = run[LinkRun.self] { drawn.append(DrawnLink(rect: run.typographicBounds.rect, url: link.url)) }
                context.draw(run)
            }
        }
        if let links { links.links = drawn }
    }
}

/// The cursor over a prose `Text` with links (a selectable `Text` keeps the I-beam over links otherwise), and the link
/// under the pointer (its destination is the tooltip, #535).
struct LinkHover: Equatable {
    enum Cursor: Equatable { case pointingHand, iBeam, arrow }

    private(set) var hovered: URL?

    /// The cursor to set as the pointer moves to `point`; nil leaves the current one.
    mutating func moved(to point: CGPoint, links: [DrawnLink]) -> Cursor? {
        let was = hovered != nil
        hovered = links.first { $0.rect.contains(point) }?.url
        return hovered != nil ? .pointingHand : was ? .iBeam : nil
    }

    /// The cursor to set as the pointer leaves the text.
    mutating func ended() -> Cursor? {
        defer { hovered = nil }
        return hovered != nil ? .arrow : nil
    }
}

extension EnvironmentValues {
    /// Prose rows stop at `TranscriptType.proseWidth` (transcript rows set it; a document preview fills its pane).
    @Entry var capsProseWidth = false
}

/// A prose block (ADR 0010): each row one `ProseText` at its indent, so its wrapped lines start under its text; a list
/// marker in a fixed column beside it; a quote bar at its left. Fixed widths only: nothing reads text layout (ADR 0009).
struct ProseRows: View {
    let rows: [ProseRow]

    /// Space above row `index` at `bodySize`: none on the first, a block gap (paragraph or heading, as the text around
    /// it says), or the next list item's spacing.
    nonisolated static func space(above index: Int, in rows: [ProseRow], bodySize: Double = TranscriptType.defaultBodySize) -> Double {
        guard index > 0 else { return 0 }
        let gap = rows[index].gap ? AgentMarkdown.gap(after: rows[index - 1].text, before: rows[index].text) : .item
        return TranscriptType.space(gap, bodySize: bodySize)
    }

    /// The prose body size, following Dynamic Type: spacing, the width cap and row widths scale with it.
    @ScaledMetric(relativeTo: .body) private var bodySize = TranscriptType.defaultBodySize
    @Environment(\.capsProseWidth) private var capsWidth

    /// How much wider than designed (`AgentMarkdown.markerDesignBodySize`) row insets and marker columns draw, so a marker
    /// fits its column at any body size; never narrower.
    nonisolated static func scale(bodySize: Double) -> Double { max(bodySize / AgentMarkdown.markerDesignBodySize, 1) }

    /// Row `index` has the same quote bar as the row above: its bar also covers the space between them.
    nonisolated static func barJoinsAbove(_ index: Int, in rows: [ProseRow]) -> Bool {
        index > 0 && rows[index].quoteBar != nil && rows[index - 1].quoteBar == rows[index].quoteBar
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                ProseRowView(row: rows[index], scale: Self.scale(bodySize: bodySize), bodySize: bodySize,
                             space: Self.space(above: index, in: rows, bodySize: bodySize),
                             barJoinsAbove: Self.barJoinsAbove(index, in: rows))
            }
        }
        // In the transcript prose stops at its readable width (#660); code, tables and images beside it keep the row's.
        .frame(maxWidth: capsWidth ? TranscriptType.proseWidth(bodySize: bodySize) : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ProseRowView: View {
    let row: ProseRow
    let scale: Double
    let bodySize: Double
    let space: Double
    let barJoinsAbove: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let marker = row.marker {
                // Never truncated: a marker wider than its column overflows into the space before it.
                SwiftUI.Text(verbatim: marker)
                    .font(TranscriptType.prose)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(width: (row.markerColumn - AgentMarkdown.markerGap) * scale, alignment: .trailing)
                    .padding(.trailing, AgentMarkdown.markerGap * scale)
            }
            ProseText(prose: row.text, bodySize: bodySize)
        }
        .padding(.leading, row.leading * scale)
        .padding(.top, space)
        .overlay(alignment: .topLeading) {
            if let bar = row.quoteBar {
                Rectangle()
                    .fill(.secondary.opacity(0.5))
                    .frame(width: AgentMarkdown.quoteBarWidth)
                    .padding(.top, barJoinsAbove ? 0 : space)
                    .padding(.leading, bar * scale)
            }
        }
    }
}

/// A prose run's `Text` with its chips and, on macOS, the pointing hand and destination tooltip over its links.
struct ProseText: View {
    let prose: AttributedString
    var bodySize = TranscriptType.defaultBodySize

    var body: some View {
        AgentMarkdown.text(prose, bodySize: bodySize)
            .font(TranscriptType.prose)
            .lineSpacing(TranscriptType.lineSpacing(bodySize: bodySize))
            .linkHover(prose)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Draws this `AgentMarkdown.text(prose)` with `ProseRenderer` (chips, link bounds); on macOS, over a link, the
    /// pointing hand, and the link reported to the surface's destination bubble (`LinkHoverDestination`, #535).
    func linkHover(_ prose: AttributedString) -> some View {
        modifier(LinkHoverModifier(hasLinks: prose.runs[AttributeScopes.FoundationAttributes.LinkAttribute.self].contains { $0.0 != nil }))
    }
}

/// One modifier chain whatever `hasLinks` is, so a streamed paragraph gaining its first link keeps its `Text` (and the
/// selection in it).
private struct LinkHoverModifier: ViewModifier {
    let hasLinks: Bool
    @State private var links = LinkRectBox()
    @State private var hover = LinkHover()
    @Environment(\.linkHoverDestination) private var bubble

    func body(content: Content) -> some View {
        content
            .textRenderer(ProseRenderer(links: hasLinks ? links : nil))
            #if os(macOS)
            .onContinuousHover { phase in
                // No `hasLinks` guard: a link that streamed away while hovered still clears on leaving.
                let before = hover.hovered
                let cursor = switch phase {
                case .active(let point): hover.moved(to: point, links: links.links)
                case .ended: hover.ended()
                }
                if hover.hovered != before { bubble?.hover(hover.hovered, by: links) }
                switch cursor {
                case .pointingHand?: NSCursor.pointingHand.set()
                case .iBeam?: NSCursor.iBeam.set()
                case .arrow?: NSCursor.arrow.set()
                case nil: break
                }
            }
            .onDisappear { bubble?.hover(nil, by: links) }
            #endif
    }
}
