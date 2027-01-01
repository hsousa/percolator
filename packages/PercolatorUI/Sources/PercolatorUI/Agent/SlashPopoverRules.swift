import Foundation
import PercolatorProtocol

/// One row of the slash-command popover.
struct SlashRow: Equatable, Identifiable {
    let name: String
    /// The composer runs it itself (marked in the popover).
    let isNative: Bool
    /// The provider id the non-native rows come from.
    let provider: String
    /// Description and argument hint; native ones from `SlashNativeDetails`. nil = no text.
    let detail: SlashCommandDetail?
    /// Character offsets in `name` to emphasise; [] for an empty query.
    let matchedOffsets: [Int]
    /// How the query matched (ranking).
    var matchTier: SlashMatchTier = .prefix
    var id: String { name }
    /// What the popover exposes to accessibility: `builtIn` or the provider id.
    var accessibilityValue: String { isNative ? "builtIn" : provider }
    var argumentHint: String? { detail?.argumentHint }
    /// The argument hint and description the popover shows with the row (never the name: the row shows it); nil without
    /// either.
    var detailText: SlashDetailText? {
        let hint = argumentHint.flatMap { $0.isEmpty ? nil : $0 }
        let description = detail?.description.flatMap { $0.isEmpty ? nil : $0 }
        guard hint != nil || description != nil else { return nil }
        return SlashDetailText(hint: hint, description: description)
    }
}

/// A row's argument hint (monospaced, first) and description, as the popover's footer or the row's subtitle shows them.
struct SlashDetailText: Equatable {
    let hint: String?
    let description: String?
}

/// Where the popover shows a command's `SlashDetailText`: in a footer for the highlighted row (a pointer or the arrow keys
/// move the highlight), or as each row's subtitle (touch: you scan and tap, there is no highlight to follow, and a footer
/// left no room for rows on a short screen).
enum SlashDetailPlacement: Equatable {
    case footer, subtitle

    #if os(iOS)
    static let current = Self.subtitle
    #else
    static let current = Self.footer
    #endif
}

/// How a row matched the query: the shared matcher's tiers (`PaletteMatcher`).
typealias SlashMatchTier = PaletteMatchTier

/// Where the popover floats (`SlashPopoverLayer`, over the whole agent surface; never in the composer's layout): by the `/`
/// of the token it completes (`frame`), `gap` above the capsule (or the token's line), rising over the transcript.
enum SlashPopoverPlacement {
    /// Between the popover's bottom and the capsule's top.
    static let gap = Spacing.s
    /// Kept clear between the popover's top and the surface's top.
    static let topMargin = Spacing.s
    /// A row's name sits list padding + row padding into the popover: the popover's edge is this far left of the field's.
    static let textInset = Spacing.xs + Spacing.s

    /// The popover's height cap above something (the capsule, or the token's line) whose top is `capsuleTop` points below the
    /// surface's top: what is left above once the gap and the top margin are kept, never negative (the list keeps one
    /// row's height regardless).
    static func maxHeight(capsuleTop: CGFloat) -> CGFloat {
        max(0, capsuleTop - gap - topMargin)
    }

    /// A row's height before Dynamic Type scaling: compact for a pointer; on iOS above the 44 pt minimum touch target, room
    /// for the name over its subtitle (`SlashDetailPlacement.subtitle`).
    #if os(iOS)
    static let rowHeight: CGFloat = 52
    #else
    static let rowHeight: CGFloat = 24
    #endif

    /// The most rows the list shows before it scrolls (#824: few, the most used first).
    static let maxVisibleRows = 5

    /// The row list's height: `rowCount` rows up to `maxVisibleRows`, plus `padding` above and below; shortened to the
    /// whole rows that fit in `available` (never a row cut in half) but never below one row.
    static func listHeight(rowCount: Int, rowHeight: CGFloat, padding: CGFloat, available: CGFloat) -> CGFloat {
        let rowHeight = max(0, finite(rowHeight)), padding = max(0, finite(padding))
        let wanted = CGFloat(max(0, min(rowCount, maxVisibleRows)))
        var shown = wanted
        if rowHeight > 0 {
            let fitting = ((finite(available) - 2 * padding) / rowHeight).rounded(.down)
            shown = min(wanted, max(1, fitting))
        }
        return shown * rowHeight + 2 * padding
    }

    /// Kept clear between a popover flipped below its line and the surface's bottom.
    static let bottomMargin = Spacing.s
    /// The tallest the popover can get: `maxVisibleRows` rows of `rowHeight` (the popover's scaled row height), the list's
    /// padding and a footer's room (`footerEstimate`; the real footer is measured inside the popover, after it shows).
    /// Decides only whether it flips below: the most it could need, whatever the rows now, so typing (fewer rows, a
    /// footer coming or going) never flips it; only the room above and below (geometry) does.
    static func preferredHeight(rowHeight: CGFloat) -> CGFloat {
        CGFloat(maxVisibleRows) * max(0, finite(rowHeight)) + 2 * Spacing.xs + footerEstimate
    }

    /// A footer's usual height (two lines of hint and description + padding), an estimate; none where rows show their
    /// detail as a subtitle.
    static let footerEstimate: CGFloat = SlashDetailPlacement.current == .footer ? 50 : 0
    /// The narrowest the popover gets before its edge leaves the token's `/` (moves left) to keep this much width.
    static let minWidth: CGFloat = 240

    /// Where the popover goes, in the layer's coordinates: `leading` (its edge), `width` (its width: up to
    /// `ContentWidth.slashPopover`, narrower near the capsule's trailing edge), `edge` (`above`: its bottom at `inset` from
    /// the layer's top, `below`: its top at `inset`), and `maxHeight` (its cap).
    struct Frame: Equatable {
        enum Edge: Equatable { case above, below }
        let leading: CGFloat
        let width: CGFloat
        let edge: Edge
        let inset: CGFloat
        let maxHeight: CGFloat
    }

    /// The popover's frame (#280) in the layer's coordinates (every rect already converted to them).
    /// - `anchor`: the `/` of the token being completed (x of the glyph, line top, line height); nil (the field couldn't
    ///   measure it) = the field's leading edge, above the capsule (the token's line is taken as the first).
    /// - Horizontal: the rows' `/` lines up with the token's (`anchor.minX − textInset`); near the capsule's trailing edge
    ///   the popover narrows (down to `minWidth`) rather than moving, then moves left; never past the capsule's edges.
    /// - Vertical: above, its bottom `gap` above the capsule for a token on the field's first visible line (as before),
    ///   else `gap` above the token's line (the line clamped into the field's visible rect, so a token scrolled out of
    ///   view keeps it at the field's edge). Flips below the line (`gap` under it, capped by the layer's bottom less
    ///   `bottomMargin`) only when the room above is under `preferredHeight` (the most it could need) and the room below is
    ///   larger.
    /// Non-finite inputs count as 0; widths, heights and the cap are never negative.
    static func frame(
        anchor: CGRect?, field: CGRect, capsule: CGRect, layerHeight: CGFloat, preferredHeight: CGFloat
    ) -> Frame {
        let capsule = finite(capsule), field = finite(field), layerHeight = max(0, finite(layerHeight))
        let anchor = anchor.map(finite)
        let wanted = (anchor?.minX ?? field.minX) - textInset
        let leading = max(capsule.minX, min(capsule.maxX - min(minWidth, capsule.width), wanted))
        let width = max(0, min(ContentWidth.slashPopover, capsule.maxX - leading))
        // The token's line, kept within the field's visible rect.
        let lineHeight = max(0, anchor?.height ?? 0)
        let lineTop = max(field.minY, min(field.maxY - lineHeight, anchor?.minY ?? field.minY))
        let lineBottom = lineTop + lineHeight
        // Within half a line of the top: the text view insets its text, so the first line starts below the field's top.
        let firstLine = lineTop - field.minY < max(lineHeight / 2, 1)
        let aboveTop = firstLine ? min(capsule.minY, lineTop) : lineTop
        let bottom = max(0, aboveTop - gap)
        let roomAbove = maxHeight(capsuleTop: aboveTop)
        let top = max(0, lineBottom + gap)
        let roomBelow = max(0, layerHeight - top - bottomMargin)
        if roomAbove < finite(preferredHeight), roomBelow > roomAbove {
            return Frame(leading: leading, width: width, edge: .below, inset: top, maxHeight: roomBelow)
        }
        return Frame(leading: leading, width: width, edge: .above, inset: bottom, maxHeight: roomAbove)
    }

    private static func finite(_ value: CGFloat) -> CGFloat { value.isFinite ? value : 0 }

    private static func finite(_ rect: CGRect) -> CGRect {
        let rect = rect.standardized
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            return CGRect(x: finite(rect.origin.x), y: finite(rect.origin.y), width: max(0, finite(rect.width)), height: max(0, finite(rect.height)))
        }
        return rect
    }
}

/// Pure rules for the slash-command popover: ranking, emphasis, selection movement, picks.
enum SlashPopoverRules {
    /// A longer query matches nothing (keeps matching cheap however much is typed).
    static let maxQueryLength = PaletteMatcher.maxQueryLength

    /// What a word boundary follows in a command name (narrower than the palette's: no spaces in names).
    static let boundaries: Set<String> = [":", "-", "_"]

    /// Rows for `query` (the word after the slash). Tiers: exact name, prefix, boundary (starts right after `:`, `-` or `_`), substring,
    /// subsequence; case-insensitive; within a tier the most used first (`usage`: the host's decayed run counts by name,
    /// #824; missing, non-positive or non-finite = unused), then native before provider, then alphabetical. A name both
    /// native and in `commands` shows once, as native; duplicates and empty names are dropped. Empty query: everything,
    /// no offsets.
    static func rows(
        for query: String, provider: String, commands: [String], native: [String], details: [String: SlashCommandDetail],
        usage: [String: Double] = [:]
    ) -> [SlashRow] {
        var seen = Set<String>()
        var ranked: [SlashRow] = []
        let candidates = native.map { ($0, true) } + commands.map { ($0, false) }
        for (name, isNative) in candidates where !name.isEmpty && seen.insert(name).inserted {
            guard let found = PaletteMatcher.match(query, in: name, boundaries: boundaries) else { continue }
            let detail = isNative ? SlashNativeDetails.detail(for: name) : details[name]
            ranked.append(SlashRow(
                name: name, isNative: isNative, provider: provider, detail: detail, matchedOffsets: found.offsets,
                matchTier: found.tier))
        }
        let score = { (name: String) in PaletteMatcher.score(usage[name]) }
        return ranked.sorted { lhs, rhs in
            if lhs.matchTier != rhs.matchTier { return lhs.matchTier < rhs.matchTier }
            let leftUse = score(lhs.name), rightUse = score(rhs.name)
            if leftUse != rightUse { return leftUse > rightUse }
            if lhs.isNative != rhs.isNative { return lhs.isNative }
            let left = lhs.name.lowercased(), right = rhs.name.lowercased()
            return left != right ? left < right : lhs.name < rhs.name
        }
    }

    /// `index` moved by `delta`, wrapping around `count` rows; 0 when there are none. Never overflows.
    static func moved(_ index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let sum = index % count + delta % count
        return (sum % count + count) % count
    }

    /// The index of the highlighted row `id` in `rows`; the first row when it is nil or no longer listed.
    static func highlightedIndex(_ id: SlashRow.ID?, in rows: [SlashRow]) -> Int {
        id.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
    }

    /// The rows the popover shows: nil (no popover) when nothing matches or Esc dismissed this very text and token.
    static func visible(_ rows: [SlashRow], at key: SlashDismissal, dismissed: SlashDismissal?) -> [SlashRow]? {
        rows.isEmpty || dismissed == key ? nil : rows
    }

    /// Picking `row` (Tab, Return, click) for `token` in `text`: always a completion, never a run (a mis-tap or an argument
    /// still to type must never send): the token becomes `/name ` (`SlashCommands.replacing`), the caret after the space,
    /// so a second Return sends.
    static func pick(_ row: SlashRow, token: SlashToken, in text: String) -> SlashPick {
        let replaced = SlashCommands.replacing(token, in: text, with: row.name)
        return SlashPick(text: replaced.text, caret: replaced.caret)
    }
}

/// What a key the field hands over (`ComposerKey`) does while the popover shows (#270): move the highlight to a row,
/// complete a row (by index), send the text as typed, dismiss, or nothing (the field's own behaviour).
enum SlashKeyAction: Equatable { case ignore, highlight(Int), complete(Int), send, dismiss }

extension SlashPopoverRules {
    /// ↑/↓ move the highlight (wrapping), Tab and Return complete (never run), Esc dismisses. Return on a highlighted row
    /// the typed word already names in full (`highlightedIsExact`: its match tier is `.exact`) has nothing to complete:
    /// it sends, as without a popover; every key is ignored while no popover
    /// shows (`rowCount` 0). Modifiers and marked text never get here (the field's `onKey` sees bare keys only).
    static func keyAction(_ key: ComposerKey, rowCount: Int, highlighted: Int, highlightedIsExact: Bool = false) -> SlashKeyAction {
        guard rowCount > 0 else { return .ignore }
        let current = min(max(0, highlighted), rowCount - 1)
        return switch key {
        case .up: .highlight(moved(current, by: -1, count: rowCount))
        case .down: .highlight(moved(current, by: 1, count: rowCount))
        case .tab: .complete(current)
        case .returnKey: highlightedIsExact ? .send : .complete(current)
        // The on-screen Return only ever completes: on iOS nothing but the Send button sends.
        case .softReturn: .complete(current)
        case .escape: .dismiss
        // ⇧⇥ is the composer's (the mode cycle), popover or not; history keys come only after ↑/↓ were left.
        case .backTab, .history, .optionReturn, .commandReturn: .ignore
        }
    }

    /// Return sends only while no popover shows (with one it completes).
    static func submitsOnReturn(popoverShowing: Bool) -> Bool { !popoverShowing }
}

/// What a pick leaves in the field: its text and the caret (an index into `text`).
struct SlashPick: Equatable {
    let text: String
    let caret: String.Index
}

/// What Esc dismissed the popover on: the text and the token under the caret. It stays hidden until either changes.
/// The range is kept as UTF-8 offsets: indices of equal strings in different encodings (the field's bridged text) compare
/// alike.
struct SlashDismissal: Equatable {
    let text: String
    let range: Range<Int>

    init(text: String, range: Range<String.Index>) {
        self.text = text
        let start = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
        self.range = start..<(start + text.utf8.distance(from: range.lowerBound, to: range.upperBound))
    }
}

/// Descriptions and argument hints of the composer's own commands (the provider's list doesn't describe them).
enum SlashNativeDetails {
    static func detail(for name: String) -> SlashCommandDetail {
        switch name {
        case "archive":
            .init(name: name, description: String(localized: "Archive this session", bundle: #bundle))
        case "clear":
            .init(name: name, description: String(localized: "Clear the conversation", bundle: #bundle))
        case "diff":
            .init(name: name, description: String(localized: "Open the diff", bundle: #bundle))
        case "fork":
            .init(name: name, description: String(localized: "Fork from the latest reply", bundle: #bundle))
        case "rename":
            .init(
                name: name, description: String(localized: "Rename this session", bundle: #bundle),
                argumentHint: String(localized: "[title]", bundle: #bundle, comment: "The argument hint of /rename: the new session title"))
        case "effort":
            .init(
                name: name, description: String(localized: "Set the reasoning effort", bundle: #bundle),
                argumentHint: String(localized: "[level]", bundle: #bundle, comment: "The argument hint of /effort: an effort level"))
        case "model":
            .init(
                name: name, description: String(localized: "Choose the model", bundle: #bundle),
                argumentHint: String(localized: "[model]", bundle: #bundle, comment: "The argument hint of /model: a model name"))
        case "permissions":
            .init(
                name: name, description: String(localized: "Choose the permission mode", bundle: #bundle),
                argumentHint: String(localized: "[mode]", bundle: #bundle, comment: "The argument hint of /permissions: a mode"))
        default:
            .init(name: name)
        }
    }
}

/// What the field measured for the slash popover's anchor (#280): the model UTF-16 `offset` it was asked for, the model
/// text before it (`prefix`, UTF-16, as the field held it), and the character's rect in the field's coordinates (nil: the
/// field couldn't measure it, e.g. no window yet).
struct ComposerAnchor: Equatable {
    let offset: Int
    let prefix: [UInt16]
    let rect: CGRect?

    /// `offset` measured in `text` (the field's model text): `prefix` is the text before it (shorter when out of range).
    init(offset: Int, text: String, rect: CGRect?) {
        self.offset = offset
        self.prefix = Array(text.utf16.prefix(max(0, offset)))
        self.rect = rect
    }
}

/// Where the popover's token `/` is (#280): `pending` = the field hasn't measured it for this token yet (the popover isn't
/// drawn: no frame at a wrong spot), `unmeasured` = it couldn't (the field's leading edge), `at` = its rect.
enum SlashAnchor: Equatable {
    case pending, unmeasured
    case at(CGRect)

    func offsetBy(dx: CGFloat, dy: CGFloat) -> Self {
        guard case .at(let rect) = self else { return self }
        return .at(rect.offsetBy(dx: dx, dy: dy))
    }

    /// The rect `SlashPopoverPlacement.frame` takes (nil = the field's edge).
    var rect: CGRect? {
        guard case .at(let rect) = self else { return nil }
        return rect
    }
}

/// Pure rules tying the field's anchor reports to the composer's token.
enum SlashAnchorRules {
    /// The token's `/` as a model UTF-16 offset into `text` (what the field measures).
    static func offset(of token: SlashToken, in text: String) -> Int {
        text.utf16.distance(from: text.startIndex, to: token.range.lowerBound)
    }

    /// The anchor for the token at `offset` in `text`: the field's `report` only when it was measured for that offset with
    /// the same text before it (a report for an earlier token, or one measured before an edit ahead of the token, is
    /// stale: `pending` until the field reports again).
    static func anchor(for report: ComposerAnchor?, offset: Int, in text: String) -> SlashAnchor {
        guard let report, report.offset == offset, offset >= 0, report.prefix.count == offset,
              text.utf16.prefix(offset).elementsEqual(report.prefix) else { return .pending }
        return report.rect.map(SlashAnchor.at) ?? .unmeasured
    }
}
