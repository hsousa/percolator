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
    /// How the query matched: a weak match (`SlashMatchTier.isWeak`) is only completed by Return, never run.
    var matchTier: SlashMatchTier = .prefix
    var id: String { name }
    /// What the popover exposes to accessibility: `builtIn` or the provider id.
    var accessibilityValue: String { isNative ? "builtIn" : provider }
    var argumentHint: String? { detail?.argumentHint }
}

/// How a row matched the query, best first. `all` = empty query (every row).
enum SlashMatchTier: Int, Comparable {
    case exact, prefix, boundary, substring, subsequence, all
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    /// Return only completes such a row: the person may not mean it (`/` alone, a typo matching as a subsequence).
    var isWeak: Bool { self == .substring || self == .subsequence || self == .all }
}

/// What picking a row does: a command that takes an argument, or matched only weakly, is completed; others completed and run.
enum SlashPickAction: Equatable { case complete, completeAndRun }

/// Where the popover floats (`SlashPopoverLayer`, over the whole agent surface; never in the composer's layout): its bottom
/// `gap` above the composer's glass capsule, rising over the transcript; its rows' text in line with the field's.
enum SlashPopoverPlacement {
    /// Between the popover's bottom and the capsule's top.
    static let gap = Spacing.s
    /// Kept clear between the popover's top and the surface's top.
    static let topMargin = Spacing.s
    /// A row's name sits list padding + row padding into the popover: the popover's edge is this far left of the field's.
    static let textInset = Spacing.xs + Spacing.s

    /// The popover's height cap for a capsule whose top is `capsuleTop` points below the surface's top: what is left above
    /// once the gap and the top margin are kept, never negative (the list keeps one row's height regardless).
    static func maxHeight(capsuleTop: CGFloat) -> CGFloat {
        max(0, capsuleTop - gap - topMargin)
    }

    /// The most rows the list shows before it scrolls.
    static let maxVisibleRows = 8

    /// The row list's height: `rowCount` rows up to `maxVisibleRows`, plus `padding` above and below; shortened to
    /// `available` but never below one row (or below the whole list when it is shorter).
    static func listHeight(rowCount: Int, rowHeight: CGFloat, padding: CGFloat, available: CGFloat) -> CGFloat {
        let ideal = CGFloat(min(rowCount, maxVisibleRows)) * rowHeight + 2 * padding
        let minimum = min(ideal, rowHeight + 2 * padding)
        return max(minimum, min(ideal, available))
    }
}

/// Pure rules for the slash-command popover: ranking, emphasis, selection movement, pick action.
enum SlashPopoverRules {
    /// A longer query matches nothing (keeps matching cheap however much is typed).
    static let maxQueryLength = 128

    private static let boundaries: Set<String> = [":", "-", "_"]

    /// Rows for `query` (the word after the slash). Tiers: exact name, prefix, boundary (starts right after `:`, `-` or `_`), substring,
    /// subsequence; case-insensitive; within a tier native before provider, then alphabetical. A name both native and in
    /// `commands` shows once, as native; duplicates and empty names are dropped. Empty query: everything, no offsets.
    static func rows(
        for query: String, provider: String, commands: [String], native: [String], details: [String: SlashCommandDetail]
    ) -> [SlashRow] {
        guard query.count <= maxQueryLength else { return [] }
        let needle = query.map { $0.lowercased() }
        var seen = Set<String>()
        var ranked: [SlashRow] = []
        let candidates = native.map { ($0, true) } + commands.map { ($0, false) }
        for (name, isNative) in candidates where !name.isEmpty && seen.insert(name).inserted {
            guard let (tier, offsets) = match(needle, in: name) else { continue }
            let detail = isNative ? SlashNativeDetails.detail(for: name) : details[name]
            ranked.append(SlashRow(
                name: name, isNative: isNative, provider: provider, detail: detail, matchedOffsets: offsets, matchTier: tier))
        }
        return ranked.sorted { lhs, rhs in
            if lhs.matchTier != rhs.matchTier { return lhs.matchTier < rhs.matchTier }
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

    static func pickAction(for row: SlashRow) -> SlashPickAction {
        if row.matchTier.isWeak { return .complete }
        guard let hint = row.argumentHint, !hint.isEmpty else { return .completeAndRun }
        return .complete
    }

    /// The rows the popover shows: nil (no popover) when nothing matches or Esc dismissed this very text and token.
    static func visible(_ rows: [SlashRow], at key: SlashDismissal, dismissed: SlashDismissal?) -> [SlashRow]? {
        rows.isEmpty || dismissed == key ? nil : rows
    }

    /// What picking `row` leaves in the field and whether it then runs. Tab (`forceComplete`), a command with an
    /// argument hint and a weak match complete to `/name `; otherwise (Return, click) the bare `/name` runs, no trailing space, so the router
    /// sees a bare command.
    static func picked(_ row: SlashRow, forceComplete: Bool) -> (text: String, runs: Bool) {
        if !forceComplete, pickAction(for: row) == .completeAndRun { return ("/\(row.name)", true) }
        return (SlashCommands.completing(row.name), false)
    }

    /// Picking `row` for `token` in `text`: a run (`picked`) only when the token is the whole field; with other text
    /// around it Return and click only complete (a send would send the whole prompt), replacing the token with
    /// `/name ` (`SlashCommands.replacing`), the caret after it.
    static func pick(_ row: SlashRow, token: SlashToken, in text: String, forceComplete: Bool) -> SlashPick {
        let picked = picked(row, forceComplete: forceComplete || !token.isWholeField)
        if picked.runs { return SlashPick(text: picked.text, caret: picked.text.endIndex, runs: true) }
        let replaced = SlashCommands.replacing(token, in: text, with: row.name)
        return SlashPick(text: replaced.text, caret: replaced.caret, runs: false)
    }
}

/// What a key the field hands over (`ComposerKey`) does while the popover shows (#270): move the highlight to a row,
/// complete or pick a row (by index), dismiss, or nothing (the field's own behaviour).
enum SlashKeyAction: Equatable { case ignore, highlight(Int), complete(Int), pick(Int), dismiss }

extension SlashPopoverRules {
    /// ↑/↓ move the highlight (wrapping), Tab completes, Return picks, Esc dismisses; every key is ignored while no popover
    /// shows (`rowCount` 0). Modifiers and marked text never get here (the field's `onKey` sees bare keys only).
    static func keyAction(_ key: ComposerKey, rowCount: Int, highlighted: Int) -> SlashKeyAction {
        guard rowCount > 0 else { return .ignore }
        let current = min(max(0, highlighted), rowCount - 1)
        return switch key {
        case .up: .highlight(moved(current, by: -1, count: rowCount))
        case .down: .highlight(moved(current, by: 1, count: rowCount))
        case .tab: .complete(current)
        case .returnKey: .pick(current)
        case .escape: .dismiss
        }
    }

    /// A Return the popover left (none shows, or a pick refused while a command runs) sends only while none shows.
    static func submitsOnReturn(popoverShowing: Bool) -> Bool { !popoverShowing }
}

/// What a pick leaves in the field: its text, the caret (an index into `text`), and whether the command then runs.
struct SlashPick: Equatable {
    let text: String
    let caret: String.Index
    let runs: Bool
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

extension SlashPopoverRules {

    /// Works on per-Character lowercased strings, so a multi-scalar lowercase can't shift offsets.
    private static func match(_ needle: [String], in name: String) -> (SlashMatchTier, [Int])? {
        guard !needle.isEmpty else { return (.all, []) }
        let hay = name.map { $0.lowercased() }
        guard needle.count <= hay.count else { return nil }
        if hay == needle { return (.exact, Array(hay.indices)) }
        let run = { (start: Int) in Array(start..<(start + needle.count)) }
        let starts = (0...(hay.count - needle.count)).filter { start in
            hay[start] == needle[0] && hay[start..<(start + needle.count)].elementsEqual(needle)
        }
        if starts.first == 0 { return (.prefix, run(0)) }
        if let start = starts.first(where: { boundaries.contains(hay[$0 - 1]) }) { return (.boundary, run(start)) }
        if let start = starts.first { return (.substring, run(start)) }
        var offsets: [Int] = []
        var next = 0
        for (offset, char) in hay.enumerated() where next < needle.count && char == needle[next] {
            offsets.append(offset)
            next += 1
        }
        return next == needle.count ? (.subsequence, offsets) : nil
    }
}

/// Descriptions and argument hints of the composer's own commands (the provider's list doesn't describe them).
enum SlashNativeDetails {
    static func detail(for name: String) -> SlashCommandDetail {
        switch name {
        case "clear":
            .init(name: name, description: String(localized: "Clear the conversation", bundle: #bundle))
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
        case "terminal":
            .init(name: name, description: String(localized: "Continue this conversation in a terminal", bundle: #bundle))
        default:
            .init(name: name)
        }
    }
}
