import SwiftUI

/// THE transcript style source (#1438): what every transcript row draws with, per archetype. A row picks an archetype
/// (line, card, request card, content block), never a number. Built on `BaseTokens`, shared with panels. Layouts take it
/// in `TranscriptLayoutContext` (so it is part of their cache key, ADR 0014); SwiftUI rows read `\.transcriptStyle`.
/// `.mac` for pointer, `.touch` for iPhone and iPad: the same geometry at the platform's body size, only request-card
/// hit targets differ. Spec: `docs/internals/transcript-style.md`.
public struct TranscriptStyle: Hashable, Sendable {
    /// A one-line row (tool line, activity, task row): mark slot, glyph, text.
    public struct Line: Hashable, Sendable {
        /// The square slot every mark centres in, so marks line up down the transcript and inside cards.
        public var markSlot: CGFloat
        /// A mark's glyph (and a spinner's) point size.
        public var glyphSize: CGFloat
        /// Between the mark slot and the text.
        public var gap: CGFloat
    }

    /// The Outlined card (task, compaction, subagent, request): no fill, hairline, header band when it has a header.
    public struct Card: Hashable, Sendable {
        public var cornerRadius: CGFloat
        /// The one inset of a card's rows from its frame (rows inside use `Line`).
        public var padding: CGFloat
        /// The outline: the label colour at this opacity.
        public var hairlineOpacity: Double
        /// The header band's fill: the label colour at this opacity.
        public var bandOpacity: Double
        /// A card that hugs its rows (task, compaction) is at least this wide and at most `maxWidth` (or the column);
        /// a card holding transcript rows (subagent) takes the column. Never scales: longer words wrap inside it.
        public var minWidth: CGFloat
        public var maxWidth: CGFloat
    }

    /// A card that needs the person: a card frame, a status-tinted header band and a "Needs you" pill.
    public struct RequestCard: Hashable, Sendable {
        public var card: Card
        /// The band's and the pill's tint (`PanelTint.Role` hex, the matching `status*` colour).
        public var tint: PanelTint.Role
        /// The band's and the pill's fill: the tint at this opacity.
        public var tintOpacity: Double
        public var pillHorizontalPadding: CGFloat
        public var pillVerticalPadding: CGFloat
        /// The least width and height of a button (touch: 44 pt; 0 = the button's own size). Never scales.
        public var minHitTarget: CGFloat
        /// An option row under the pointer: the label colour at this opacity.
        public var hoverOpacity: Double
        /// A footer button that isn't the prominent one: the label colour at this opacity.
        public var buttonFillOpacity: Double
        /// A footer button's and a question tab's corners.
        public var controlCornerRadius: CGFloat
        /// A button pressed, a button disabled: the whole button at these opacities.
        public var pressedOpacity: Double
        public var disabledOpacity: Double
        /// A key hint's cap: corners, fill (the label colour at this opacity); on a prominent button, white at
        /// `onAccentFillOpacity` outlined at `onAccentBorderOpacity` (else the card hairline).
        public var keyCapCornerRadius: CGFloat
        public var keyCapFillOpacity: Double
        public var onAccentFillOpacity: Double
        public var onAccentBorderOpacity: Double
        /// A multi-select option's check box corners (a single choice is a circle).
        public var checkboxCornerRadius: CGFloat
        /// An unselected choice mark's and a question tab number's outline: the label colour at this opacity.
        public var controlBorderOpacity: Double
        /// The "Recommended" pill: the accent at this opacity.
        public var accentFillOpacity: Double
        /// A sent preview box: corners, fill (the quaternary label at this opacity; drawn: `.quaternaryHalf`).
        public var previewCornerRadius: CGFloat
        public var previewFillOpacity: Double
        /// An answered record's options not chosen.
        public var dimmedOpacity: Double

        /// What a request card's header band is filled with.
        public enum Band: Hashable, Sendable {
            /// Waiting on the person: the tint at this opacity, with the "Needs you" pill.
            case needsYou(PanelTint.Role, opacity: Double)
            /// Answered (a record's read-only card): the plain card band.
            case plain(opacity: Double)
        }

        /// The band while the card is `pending`, else the plain card band.
        public func band(pending: Bool) -> Band {
            pending ? .needsYou(tint, opacity: tintOpacity) : .plain(opacity: card.bandOpacity)
        }
    }

    /// Code, diff, table, raw output: rounded, outlined, on the code fill (`SyntaxPalette.fill`).
    public struct ContentBlock: Hashable, Sendable {
        public var cornerRadius: CGFloat
        public var hairlineOpacity: Double
    }

    public var line: Line
    public var card: Card
    public var requestCard: RequestCard
    public var contentBlock: ContentBlock
    /// The body size these values are designed at; `scaled(bodySize:)` scales from it.
    public var designBodySize: CGFloat

    private static func make(glyphSize: CGFloat, minHitTarget: CGFloat, designBodySize: CGFloat) -> TranscriptStyle {
        let card = Card(cornerRadius: BaseTokens.cardCornerRadius, padding: Spacing.l,
                        hairlineOpacity: BaseTokens.hairlineOpacity, bandOpacity: BaseTokens.bandOpacity, minWidth: 280,
                        maxWidth: 520)
        return TranscriptStyle(
            line: Line(markSlot: BaseTokens.markSlot, glyphSize: glyphSize, gap: Spacing.m),
            card: card,
            requestCard: RequestCard(card: card, tint: .attention, tintOpacity: BaseTokens.tintedFillOpacity,
                                     pillHorizontalPadding: Spacing.m, pillVerticalPadding: Spacing.xxs,
                                     minHitTarget: minHitTarget, hoverOpacity: 0.03, buttonFillOpacity: 0.07,
                                     controlCornerRadius: 8, pressedOpacity: 0.8, disabledOpacity: 0.4,
                                     keyCapCornerRadius: 5, keyCapFillOpacity: 0.06, onAccentFillOpacity: 0.2,
                                     onAccentBorderOpacity: 0.25, checkboxCornerRadius: 6, controlBorderOpacity: 0.34,
                                     accentFillOpacity: 0.12, previewCornerRadius: 6, previewFillOpacity: 0.5,
                                     dimmedOpacity: 0.42),
            contentBlock: ContentBlock(cornerRadius: BaseTokens.cardCornerRadius, hairlineOpacity: BaseTokens.hairlineOpacity),
            designBodySize: designBodySize
        )
    }

    /// Pointer (macOS): designed at 15 pt prose.
    public static let mac = make(glyphSize: 15, minHitTarget: 0, designBodySize: 15)
    /// Touch (iPhone, iPad): designed at 17 pt (`.body` at the default text size); 44 pt request-card buttons.
    public static let touch = make(glyphSize: 17, minHitTarget: 44, designBodySize: 17)

    /// This platform's style.
    public static var current: TranscriptStyle {
        #if os(macOS)
        .mac
        #else
        .touch
        #endif
    }

    /// The style at body size `bodySize`: sizes and insets grow with the text (slot, glyph, gaps, paddings); radii,
    /// opacities and hit targets stay (radii are the base tokens panels share; a hit target is a finger, not text).
    public func scaled(bodySize: Double) -> TranscriptStyle {
        guard bodySize > 0, bodySize != designBodySize else { return self }
        let factor = bodySize / designBodySize
        var style = self
        style.line.markSlot *= factor
        style.line.glyphSize *= factor
        style.line.gap *= factor
        style.card.padding *= factor
        style.requestCard.card.padding *= factor
        style.requestCard.pillHorizontalPadding *= factor
        style.requestCard.pillVerticalPadding *= factor
        style.designBodySize = bodySize
        return style
    }
}

extension EnvironmentValues {
    /// The transcript style hosted (SwiftUI) rows draw with: the surface sets it scaled to its body size.
    @Entry public var transcriptStyle: TranscriptStyle = .current
}

/// Sets `\.transcriptStyle` to this platform's style at the prose body size (Dynamic Type on iOS).
struct TranscriptStyleEnvironment: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var bodySize = TranscriptType.defaultBodySize

    func body(content: Content) -> some View {
        content.environment(\.transcriptStyle, TranscriptStyle.current.scaled(bodySize: bodySize))
    }
}

extension View {
    /// Hosted transcript rows below read `\.transcriptStyle` scaled to the text size.
    func transcriptStyleEnvironment() -> some View { modifier(TranscriptStyleEnvironment()) }
}
