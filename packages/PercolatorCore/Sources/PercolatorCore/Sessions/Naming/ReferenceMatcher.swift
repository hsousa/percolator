import Foundation

struct ReferenceMatch: Equatable, Sendable {
    var id: String
    var label: String
    var reference: ReferenceConfig
    /// The prompt with the id (and a `#` right before it) removed and whitespace collapsed: what the one-shot names.
    var remainder: String
}

/// The first configured reference pattern that matches a prompt. Patterns are validated at config load; one that
/// still doesn't compile is skipped, never fatal.
///
/// Patterns can come from a repo's `.percolator.json` and are not trust-gated, so they are untrusted input: only
/// the first `maxPromptLength` scalars are matched, an id longer than `maxIDLength` is no match, and each pattern
/// shares one `matchBudget` of matching time (once spent, no further reference is tried). The deadline is why this uses `NSRegularExpression` and not Swift's
/// `Regex`: Swift's engine has no match limit and ignores task cancellation (a pattern like `(a+)+$` pins a thread
/// for good), while ICU reports progress during a match (`.reportProgress`) and lets the caller stop it. The two
/// dialects agree on what references use (named groups, `\b`, `\d`, `\S`, non-capturing groups).
enum ReferenceMatcher {
    static let maxPromptLength = 2048
    static let maxIDLength = 64
    static let matchBudget: Duration = .milliseconds(250)

    static func match(_ prompt: String, references: [ReferenceConfig]) -> ReferenceMatch? {
        let prompt = NameNormalizer.withoutAttachmentTokens(prompt)
        // The cut can truncate an id at the end of a very long prompt; references are expected near the start.
        let head = String(String.UnicodeScalarView(prompt.unicodeScalars.prefix(maxPromptLength)))
        let deadline = ContinuousClock.now + matchBudget
        for reference in references {
            if ContinuousClock.now >= deadline { return nil }
            guard let found = firstMatch(of: reference.pattern, in: head, deadline: deadline) else { continue }
            let id = String(head[found])
            guard !id.isEmpty, id.count <= maxIDLength else { continue }
            let label = (reference.label ?? "{id}").replacingOccurrences(of: "{id}", with: id)
            return ReferenceMatch(
                id: id, label: label, reference: reference,
                remainder: remainder(of: prompt, removing: NSRange(found, in: head))
            )
        }
        return nil
    }

    /// The `id` group's range in `text`, or nil for no match, no `id` group, a group that didn't take part, an
    /// invalid pattern or a match that ran out of time.
    private static func firstMatch(of pattern: String, in text: String, deadline: ContinuousClock.Instant) -> Range<String.Index>? {
        guard pattern.contains("(?<id>"), let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var result: NSTextCheckingResult?
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) { match, flags, stop in
            if flags.contains(.progress) {
                if ContinuousClock.now >= deadline { stop.pointee = true }
                return
            }
            result = match
            stop.pointee = true
        }
        guard let result, result.numberOfRanges > 0 else { return nil }
        // An absent group yields NSNotFound (no exception, as `pattern.contains("(?<id>")` already ensures a group exists).
        let range = result.range(withName: "id")
        guard range.location != NSNotFound else { return nil }
        return Range(range, in: text)
    }

    /// `prompt` without the id range (given in UTF-16 units of its prefix) and without a `#` just before it.
    private static func remainder(of prompt: String, removing idRange: NSRange) -> String {
        let start = String.Index(utf16Offset: idRange.location, in: prompt)
        let end = String.Index(utf16Offset: idRange.location + idRange.length, in: prompt)
        var before = prompt[..<start]
        if before.hasSuffix("#") { before = before.dropLast() }
        let joined = String(before) + " " + String(prompt[end...])
        return joined.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
