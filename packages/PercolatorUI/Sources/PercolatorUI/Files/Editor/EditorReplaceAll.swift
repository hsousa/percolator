import Foundation
import PercolatorProtocol

/// The find bar's Replace All as one edit (#1171): the matched ranges (against the text before any replacement) become
/// one op batch in text order, each op's offset shifted by the ones before it, so the batch applies in one pass and is
/// one undo step. A range overlapping an earlier one, out of bounds or splitting a surrogate pair is dropped (never
/// misapplied), as is a second empty match at one point and a replacement that changes nothing.
public enum EditorReplaceAll {
    /// `replacements`: one per range, or one for all of them (AppKit passes either).
    public static func ops(ranges: [NSRange], replacements: [String], in text: NSString) -> [TextOp] {
        guard !replacements.isEmpty else { return [] }
        let pairs = ranges.enumerated().map { index, range in
            (range, replacements.count == ranges.count ? replacements[index] : replacements[0])
        }
        let ordered = pairs.enumerated().sorted { lhs, rhs in
            lhs.element.0.location != rhs.element.0.location
                ? lhs.element.0.location < rhs.element.0.location : lhs.offset < rhs.offset
        }.map(\.element)
        var ops: [TextOp] = []
        var end = 0
        var lastEmptyAt: Int?
        var shift = 0
        for (range, replacement) in ordered {
            guard range.location != NSNotFound, range.location >= end, range.length >= 0,
                  range.location <= text.length, range.length <= text.length - range.location,
                  !splitsPair(range.location, in: text), !splitsPair(range.location + range.length, in: text) else { continue }
            if range.length == 0 {
                if lastEmptyAt == range.location { continue }
                lastEmptyAt = range.location
            }
            end = range.location + range.length
            let inserted = (replacement as NSString).length
            if text.substring(with: range) != replacement {
                ops.append(TextOp(offset: range.location + shift, length: range.length, text: replacement))
                shift += inserted - range.length
            }
        }
        return ops
    }

    private static func splitsPair(_ boundary: Int, in text: NSString) -> Bool {
        boundary > 0 && boundary < text.length && UTF16.isLeadSurrogate(text.character(at: boundary - 1))
            && UTF16.isTrailSurrogate(text.character(at: boundary))
    }
}
