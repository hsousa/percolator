import Foundation
import PercolatorProtocol

/// Recognises Claude's usage limits in its stream-json output: a `rate_limit_event` that isn't allowed, or an error
/// `result` that says so. Part of `ClaudeAdapter`'s knowledge of Claude's format; pure, modelled on `AuthFailureDetector`.
enum LimitDetector {
    /// Longer result text is prose (the model explaining something), not Claude's own one-line error.
    static let maxTextLength = 600

    private static let phrases = ["usage limit", "hit your limit"]
    /// "limit reached" only after a qualifier that makes it a usage limit ("session limit reached", "5-hour limit
    /// reached"), so "Context limit reached" or "Max turns limit reached" are ordinary errors.
    private static var qualifiedLimitReached: Regex<Substring> {
        #/(?:^|[^a-z])(?:usage|session|weekly|daily|your|\d+[- ]?hours?|\d+h|\d+[- ]?days?|seven[- ]days?) limit reached/#
    }
    /// "hit your <qualifier> limit" ("You've hit your 5-hour limit", #1079); "hit your context limit" isn't one.
    private static var hitQualifiedLimit: Regex<Substring> {
        #/hit your (?:usage|session|weekly|daily|\d+[- ]?hours?|\d+h|\d+[- ]?days?|seven[- ]days?) limit/#
    }
    /// Epoch seconds beyond this (the year 5138) are garbage, not a reset.
    private static let latestEpoch: Double = 1e11

    /// From a `rate_limit_event`'s `rate_limit_info`; nil when `status` is "allowed" (or "allowed_warning", a warning
    /// only) or missing.
    static func limit(fromInfo info: JSONValue) -> AgentLimit? {
        guard let status = info["status"]?.stringValue, !status.isEmpty, !status.hasPrefix("allowed") else { return nil }
        let type = info["rateLimitType"]?.stringValue ?? ""
        let kind: AgentLimit.Kind = if type == "five_hour" { .session } else if type.hasPrefix("seven_day") { .weekly } else { .other }
        let overage: Bool? = if info["isUsingOverage"]?.boolValue == true || info["overageStatus"]?.stringValue == "allowed" {
            true
        } else if info["isUsingOverage"]?.boolValue != nil || info["overageStatus"]?.stringValue != nil {
            false
        } else {
            nil
        }
        return AgentLimit(kind: kind, resetsAt: info["resetsAt"]?.doubleValue.flatMap(epoch), overageAvailable: overage)
    }

    /// From an error `result`: `apiErrorStatus == 429`, or capped text that mentions a usage limit ("usage limit", "hit
    /// your limit", "hit your 5-hour limit", or "limit reached" after a usage qualifier such as "5-hour"). Parses "resets <time>" (or Claude's older "…limit reached|<epoch>") when it is an ISO
    /// date or epoch seconds; otherwise nil reset.
    static func limit(fromResultText text: String?, apiErrorStatus: Int?) -> AgentLimit? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let capped = trimmed.count <= maxTextLength ? trimmed.lowercased() : nil
        let mentionsLimit = capped.map { text in
            phrases.contains(where: text.contains) || text.contains(qualifiedLimitReached) || text.contains(hitQualifiedLimit)
        } ?? false
        guard apiErrorStatus == 429 || mentionsLimit else { return nil }
        return AgentLimit(kind: .other, resetsAt: capped.flatMap(reset))
    }

    /// The time after "resets " or a trailing "|", when it is an ISO 8601 date or epoch seconds.
    private static func reset(in text: String) -> Date? {
        var candidates: [Substring] = []
        if let range = text.range(of: "resets ") {
            candidates.append(text[range.upperBound...].prefix { !$0.isWhitespace })
        }
        if let bar = text.lastIndex(of: "|") {
            candidates.append(text[text.index(after: bar)...].prefix { !$0.isWhitespace })
        }
        for candidate in candidates {
            let token = String(candidate.trimmingCharacters(in: CharacterSet(charactersIn: ".,;)")))
            if let date = ClaudeAdapter.timestamp(token.uppercased()) { return date }
            if !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isNumber }), let seconds = Double(token), let date = epoch(seconds) {
                return date
            }
        }
        return nil
    }

    private static func epoch(_ seconds: Double) -> Date? {
        guard seconds > 0, seconds < latestEpoch else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
