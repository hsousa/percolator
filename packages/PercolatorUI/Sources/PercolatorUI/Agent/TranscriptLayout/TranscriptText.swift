import CoreText
import Foundation

/// What a run draws as (ADR 0014): the cell picks its colour when it draws, so a layout holds no appearance and a light
/// or dark switch lays nothing out again.
enum TextRole: Int, Sendable {
    case primary, secondary, link, code
    /// A failure's words (`Color.statusError`): a failed turn's footer.
    case error
    /// Highlighted code (a tool's diff, #736): `SyntaxPalette` per kind.
    case keyword, string, comment, number, function, type, property
    /// An edit's "+N" / "−M" (`Color.diffAdded` / `.diffRemoved`).
    case added, removed
    /// The activity line's queue chip while waiting (`Color.statusWaitingText`).
    case waiting

    /// A highlight span's role: its `SyntaxPalette` kind, else the text colour.
    static func syntax(_ kind: HighlightKind) -> TextRole {
        switch kind {
        case .keyword: .keyword
        case .string: .string
        case .comment: .comment
        case .number, .constant: .number
        case .function: .function
        case .type: .type
        case .property: .property
        case .added, .removed, .operatorSymbol, .punctuation, .plain: .primary
        }
    }
}

extension NSAttributedString.Key {
    /// A run's `TextRole` raw value; absent = `.primary`.
    static let transcriptRole = NSAttributedString.Key("percolator.transcript.role")
    /// An inline code span's run (with its no-break-space padding): `TextLayout` merges these into chips.
    static let transcriptChip = NSAttributedString.Key("percolator.transcript.chip")
    /// A link run's destination (`URL`).
    static let transcriptLink = NSAttributedString.Key("percolator.transcript.link")
    /// A strikethrough run: `TextLayout` records a strike over it (CoreText draws none).
    static let transcriptStrike = NSAttributedString.Key("percolator.transcript.strike")
    /// A prompt attachment token's run (`PromptTokenRuns`): `TextLayout` records its wash.
    static let transcriptToken = NSAttributedString.Key("percolator.transcript.token")
    /// A prompt's `/command` candidate (`CommandMark`): the painter tints it while the agent's commands hold it (#1712), so a
    /// changed command list lays nothing out again.
    static let transcriptCommand = NSAttributedString.Key("percolator.transcript.command")
}

/// The transcript's CoreText fonts at one body size (#660 `TranscriptType` scale). CTFonts are immutable and safe to
/// share across threads.
struct TranscriptFonts: @unchecked Sendable {
    let bodySize: Double
    let body: CTFont
    let bold: CTFont
    let italic: CTFont
    let boldItalic: CTFont
    let code: CTFont
    /// List markers: body with monospaced digits, so `9.` and `10.` line up in their column.
    let marker: CTFont
    /// Headings by level 1...3 (deeper levels draw as 3), semibold.
    let headings: [CTFont]

    static func make(bodySize: Double) -> TranscriptFonts {
        let body = system(size: bodySize)
        let codeSize = TranscriptType.inlineCodeSize(bodySize: bodySize)
        return TranscriptFonts(
            bodySize: bodySize, body: body, bold: traits(body, .traitBold), italic: traits(body, .traitItalic),
            boldItalic: traits(body, [.traitBold, .traitItalic]), code: monospaced(size: codeSize),
            marker: monospacedDigits(body),
            headings: (1 ... 3).map { semibold(size: TranscriptType.headingSize(level: $0, bodySize: bodySize)) })
    }

    func heading(_ level: Int) -> CTFont { headings[min(max(level, 1), 3) - 1] }

    /// A gap line between joined prose blocks, sized for its gap (`TranscriptType.gapFontSize`).
    func gap(_ gap: ProseGap) -> CTFont { Self.system(size: TranscriptType.gapFontSize(gap, bodySize: bodySize)) }

    static func system(size: Double) -> CTFont {
        CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    static func semibold(size: Double) -> CTFont { weighted(size: size, weight: 0.3) }

    /// The system font at a weight trait (0.23 medium, 0.3 semibold).
    static func weighted(size: Double, weight: Double) -> CTFont {
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(system(size: size), size, nil, descriptor)
    }

    /// The system monospaced design (SF Mono). The trait has no public CoreText constant; its key and value are the
    /// strings AppKit and UIKit's monospaced system fonts carry.
    static func monospaced(size: Double, semibold: Bool = false, weight: Double? = nil) -> CTFont {
        var traits: [CFString: Any] = ["NSCTFontUIFontDesignTrait" as CFString: "NSCTFontUIFontDesignMonospaced"]
        if let weight = semibold ? 0.3 : weight { traits[kCTFontWeightTrait] = weight }
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateCopyWithAttributes(system(size: size), size, nil, descriptor)
    }

    static func monospacedDigits(_ font: CTFont) -> CTFont {
        let feature: [CFString: Any] = [kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
                                        kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector]
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFeatureSettingsAttribute: [feature]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(font, 0, nil, descriptor)
    }

    static func traits(_ font: CTFont, _ traits: CTFontSymbolicTraits) -> CTFont {
        CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font
    }
}

/// Agent Markdown prose runs -> CoreText strings (the `AgentMarkdown.text` styling, as attributes CoreText reads).
enum TranscriptText {
    static let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    static let contextColorKey = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)

    /// Code spans mono at the inline code size (a heading's size and semibold inside one), tagged chip; links tagged with
    /// their destination; headings sized and semibold; strong/emphasis bold/italic over any of those; strikethrough
    /// tagged; gap lines sized for their gap.
    static func attributed(_ prose: AttributedString, fonts: TranscriptFonts, role: TextRole = .primary) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in prose.runs {
            let text = String(prose[run.range].characters)
            var font = fonts.body
            var runRole = role
            var attributes: [NSAttributedString.Key: Any] = [contextColorKey: true]
            if let gap = run[GapKey.self] {
                font = fonts.gap(gap)
            } else if run[InlineCodeKey.self] == true {
                if let level = run[HeadingKey.self] {
                    font = TranscriptFonts.monospaced(size: TranscriptType.headingSize(level: level, bodySize: fonts.bodySize),
                                                      semibold: true)
                } else {
                    font = fonts.code
                }
                attributes[.transcriptChip] = true
                runRole = .code
            } else if let level = run[HeadingKey.self] {
                font = fonts.heading(level)
            }
            // Emphasis over whatever font the run took (a heading, a code span), as SwiftUI `Text` applies the intent.
            if run[GapKey.self] == nil, let intent = run.inlinePresentationIntent {
                let strong = intent.contains(.stronglyEmphasized), emphasized = intent.contains(.emphasized)
                if font === fonts.body {
                    font = strong && emphasized ? fonts.boldItalic : strong ? fonts.bold : emphasized ? fonts.italic : font
                } else {
                    let traits: CTFontSymbolicTraits = [strong ? .traitBold : [], emphasized ? .traitItalic : []]
                    if !traits.isEmpty { font = TranscriptFonts.traits(font, traits) }
                }
                if intent.contains(.strikethrough) { attributes[.transcriptStrike] = true }
            }
            if let link = run.link {
                attributes[.transcriptLink] = link
                runRole = .link
            }
            attributes[fontKey] = font
            attributes[.transcriptRole] = runRole.rawValue
            out.append(NSAttributedString(string: text, attributes: attributes))
        }
        return out
    }

    /// Plain text in one font and role (a list marker, a label).
    static func plain(_ text: String, font: CTFont, role: TextRole = .primary) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [fontKey: font, contextColorKey: true, .transcriptRole: role.rawValue])
    }
}
