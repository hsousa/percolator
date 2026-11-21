import SwiftUI

/// The transcript's type scale (#660): agent prose and prompts at 15 pt on macOS (`.body`, with Dynamic Type, on iOS);
/// everything else on system text styles. Prose spacing is a ratio of the body size, so it holds at every Dynamic Type
/// size, and stops growing past `maxSpacingBodySize` (the accessibility sizes open their lines up on their own).
enum TranscriptType {
    /// The body size prose spacing is designed at (macOS prose).
    static let designBodySize = 15.0
    #if os(macOS)
    /// The prose body size before Dynamic Type: the base of every `@ScaledMetric(relativeTo: .body)` prose metric.
    static let defaultBodySize = 15.0
    /// Agent prose and prompt bubbles. macOS has no Dynamic Type: the one custom size the design system allows.
    static let prose = Font.system(size: 15)
    /// Tool results, activity labels, the turn footer.
    static let metadata = Font.system(size: 12)
    /// An expanded thought.
    static let thinking = Font.body
    /// Code blocks, tool output and diffs (`codeSize`).
    static let code = Font.system(size: 14, design: .monospaced)
    #else
    static let defaultBodySize = 17.0
    static let prose = Font.body
    static let metadata = Font.caption
    static let thinking = Font.callout
    static let code = Font.callout.monospaced()
    #endif
    /// Between an expanded thought's lines (13/19 on macOS).
    static let thinkingLineSpacing = 3.0

    // A thought's text styles as point sizes for the drawn rows (ADR 0014), scaled with the body size: macOS `.body` 14,
    // `.callout` 13, `.caption2` 11 beside 15 pt prose; iOS `.callout` 16, `.caption2` 11 beside `.body` 17.
    #if os(macOS)
    private static let thinkingRatios = (thought: 14.0, label: 13.0, chevron: 11.0)
    #else
    private static let thinkingRatios = (thought: 16.0, label: 16.0, chevron: 11.0)
    #endif

    /// An expanded thought's text (`thinking`).
    static func thinkingSize(bodySize: Double) -> Double { bodySize * thinkingRatios.thought / defaultBodySize }
    /// A thought's `Thinking…`/`Thought` label (`.callout`).
    static func thinkingLabelSize(bodySize: Double) -> Double { bodySize * thinkingRatios.label / defaultBodySize }
    /// A thought's disclosure chevron (`.caption2`).
    static func thinkingChevronSize(bodySize: Double) -> Double { bodySize * thinkingRatios.chevron / defaultBodySize }

    /// The system text styles the drawn status rows use (ADR 0014), as point sizes scaled by the body size: what the
    /// SwiftUI rows get from `.callout`, `.caption`, `TranscriptType.metadata`.
    enum Style: Sendable {
        case body, callout, caption, caption2, metadata
    }

    #if os(macOS)
    // macOS: body 14, callout 13, caption 11, caption2 11, metadata 12 beside 15 pt prose.
    private static func designSize(_ style: Style) -> Double {
        switch style {
        case .body: 14
        case .callout: 13
        case .caption, .caption2: 11
        case .metadata: 12
        }
    }
    #else
    // iOS at the default Dynamic Type size: body 17, callout 16, caption 12, caption2 11.
    private static func designSize(_ style: Style) -> Double {
        switch style {
        case .body: 17
        case .callout: 16
        case .caption, .metadata: 12
        case .caption2: 11
        }
    }
    #endif

    static func size(_ style: Style, bodySize: Double) -> Double { bodySize * designSize(style) / defaultBodySize }

    /// Body sizes past this add no more line spacing or gap (iOS's largest non-accessibility body).
    static let maxSpacingBodySize = 23.0
    /// Extra space between prose lines at the design size: 15 pt text on 23 pt lines.
    static let designLineSpacing = 5.0

    static func spacingScale(bodySize: Double) -> Double { min(bodySize, maxSpacingBodySize) / designBodySize }

    static func lineSpacing(bodySize: Double) -> Double { designLineSpacing * spacingScale(bodySize: bodySize) }

    /// Space between two prose rows, the last line of one to the first of the next: line spacing plus the gap's extra.
    static func space(_ gap: ProseGap, bodySize: Double) -> Double {
        (designLineSpacing + gap.designExtra) * spacingScale(bodySize: bodySize)
    }

    /// The blank line a gap is inside one `Text`, where a line spacing sits on each side of it, so a joined gap draws the
    /// same `space` as a row gap. At least 1 pt.
    static func gapLineHeight(_ gap: ProseGap, bodySize: Double) -> Double {
        max(space(gap, bodySize: bodySize) - 2 * lineSpacing(bodySize: bodySize), 1)
    }

    /// The font size of that blank line (a system font line is about 1.2 times its size).
    static func gapFontSize(_ gap: ProseGap, bodySize: Double) -> Double { gapLineHeight(gap, bodySize: bodySize) / 1.2 }

    /// Heading sizes: 23 / 18 / 15 at the design size, semibold.
    static func headingSize(level: Int, bodySize: Double) -> Double {
        bodySize * (level <= 1 ? 23.0 : level == 2 ? 18.0 : 15.0) / designBodySize
    }

    /// Inline code a point under the prose around it: SF Mono reads larger than SF Pro at one size.
    static func inlineCodeSize(bodySize: Double) -> Double { bodySize * 14 / designBodySize }

    /// Code blocks, tool output and diffs (#857): prose − 1, so 14 pt beside 15 pt prose on macOS, scaled with the body
    /// size. iOS keeps its callout (16 beside 17).
    static func codeSize(bodySize: Double) -> Double { bodySize * designCodeSize / defaultBodySize }
    #if os(macOS)
    private static let designCodeSize = 14.0
    #else
    private static let designCodeSize = 16.0
    #endif

    /// Widest a prose row draws (`ContentWidth.prose`, about 88 characters a line), wider with the body size so the line
    /// length holds; never narrower.
    static func proseWidth(bodySize: Double) -> Double {
        Double(ContentWidth.prose) * max(bodySize / designBodySize, 1)
    }
}

/// What separates two prose blocks (#660). A heading takes the larger space above it and the smaller below.
enum ProseGap: Int, Hashable, Sendable {
    case paragraph, beforeHeading, afterHeading, item

    /// The space this gap adds over plain line spacing, at the design size.
    var designExtra: Double {
        switch self {
        case .paragraph: 12
        case .beforeHeading: 24
        case .afterHeading, .item: 6
        }
    }
}
