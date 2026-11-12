import Foundation
import Synchronization
import SwiftUI

/// Marks an inline code run inside a prose `Text` (`Text` custom attributes can't ride an `AttributedString`).
struct InlineCodeChip: TextAttribute {}

/// Marks a link run inside a prose `Text`.
struct LinkRun: TextAttribute {}

extension AgentMarkdown {
    /// A stretch of a prose run with one styling: the `Text` is built from these.
    struct Part {
        var text: AttributedString
        var code: Bool
        var link: Bool
        var heading: Int?
    }

    static func parts(of prose: AttributedString) -> [Part] {
        prose.runs[InlineCodeKey.self, HeadingKey.self, AttributeScopes.FoundationAttributes.LinkAttribute.self].map { code, heading, link, range in
            Part(text: AttributedString(prose[range]), code: code == true, link: link != nil, heading: heading)
        }
    }

    /// One `Text` for a prose run: code parts monospaced, primary and tagged `InlineCodeChip`; link parts tagged
    /// `LinkRun`; heading parts sized and semibold.
    @MainActor static func text(_ prose: AttributedString) -> SwiftUI.Text {
        joined(parts(of: prose).map { part in
            var text = SwiftUI.Text(part.text)
            if part.code { text = text.monospaced().foregroundStyle(.primary).customAttribute(InlineCodeChip()) }
            if part.link { text = text.customAttribute(LinkRun()) }
            if let heading = part.heading {
                text = text.font(heading <= 1 ? .title2 : heading == 2 ? .title3 : .headline).fontWeight(.semibold)
            }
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
    static let opacity = 0.08

    /// One rect per code span from a line's runs (`(bounds, isChip)` in order): consecutive chip runs are one span
    /// (its thin-space padding falls back to another font, so a span is several runs).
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

/// Where the last draw put a prose `Text`'s link runs (its own coordinates). Written while drawing, read on hover: a
/// plain box, never observed, so a draw invalidates nothing.
final class LinkRectBox: Sendable {
    private let stored = Mutex<[CGRect]>([])
    var rects: [CGRect] {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

/// Draws a prose `Text`: a rounded chip behind each inline code span, then the glyphs; records link run bounds.
/// Drawing only: no geometry readers, preferences or layout keys, so nothing feeds back into the cell's layout.
struct ProseRenderer: TextRenderer {
    let links: LinkRectBox?

    func draw(layout: SwiftUI.Text.Layout, in context: inout GraphicsContext) {
        var linkRects: [CGRect] = []
        for line in layout {
            let runs = line.map { ($0.typographicBounds.rect, $0[InlineCodeChip.self] != nil) }
            for chip in ChipRects.merge(runs) {
                context.fill(
                    Path(roundedRect: chip, cornerRadius: ChipRects.cornerRadius, style: .continuous),
                    with: .color(.primary.opacity(ChipRects.opacity))
                )
            }
            for run in line {
                if run[LinkRun.self] != nil { linkRects.append(run.typographicBounds.rect) }
                context.draw(run)
            }
        }
        if let links { links.rects = linkRects }
    }
}

/// The cursor over a prose `Text` with links (a selectable `Text` keeps the I-beam over links otherwise).
struct LinkHover {
    enum Cursor: Equatable { case pointingHand, iBeam, arrow }

    private var overLink = false

    /// The cursor to set as the pointer moves to `point`; nil leaves the current one.
    mutating func moved(to point: CGPoint, links: [CGRect]) -> Cursor? {
        let was = overLink
        overLink = links.contains { $0.contains(point) }
        return overLink ? .pointingHand : was ? .iBeam : nil
    }

    /// The cursor to set as the pointer leaves the text.
    mutating func ended() -> Cursor? {
        defer { overLink = false }
        return overLink ? .arrow : nil
    }
}

/// A prose run's `Text` with its chips and, on macOS, the pointing hand over its links.
struct ProseText: View {
    let prose: AttributedString
    private let hasLinks: Bool
    @State private var links = LinkRectBox()
    @State private var hover = LinkHover()

    init(prose: AttributedString) {
        self.prose = prose
        hasLinks = prose.runs[AttributeScopes.FoundationAttributes.LinkAttribute.self].contains { $0.0 != nil }
    }

    var body: some View {
        AgentMarkdown.text(prose)
            .lineSpacing(AgentMarkdown.lineSpacing)
            .textRenderer(ProseRenderer(links: hasLinks ? links : nil))
            .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            .onContinuousHover { phase in
                guard hasLinks else { return }
                let cursor = switch phase {
                case .active(let point): hover.moved(to: point, links: links.rects)
                case .ended: hover.ended()
                }
                switch cursor {
                case .pointingHand?: NSCursor.pointingHand.set()
                case .iBeam?: NSCursor.iBeam.set()
                case .arrow?: NSCursor.arrow.set()
                case nil: break
                }
            }
            #endif
    }
}
