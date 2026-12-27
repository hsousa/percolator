import Foundation

/// Text a web page wrote, on its way into an agent's prompt (ADR 0069). The host cleaned it already; the page is hostile,
/// so nothing here relies on that.
enum PageText {
    /// `text` on one line, at most `max` UTF-8 bytes: line breaks and controls become spaces; characters that show nothing
    /// or turn the reading direction (format, unassigned, private use) go.
    static func line(_ text: String, max: Int) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: kept.append(" ")
            case .format, .surrogate, .unassigned, .privateUse: continue
            default: kept.append(scalar)
            }
        }
        return HostCacheStore.truncated(String(kept), toBytes: max)
    }

    /// `[Image #n]` and `[File #n]` place a prompt's attachments (`PromptSegments`): text that only looks like one is defused.
    static func withoutPlaceholders(_ text: String) -> String {
        text.replacingOccurrences(of: "[Image #", with: "(Image #", options: .literal)
            .replacingOccurrences(of: "[File #", with: "(File #", options: .literal)
    }
}
