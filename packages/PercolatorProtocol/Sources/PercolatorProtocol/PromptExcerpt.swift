import Foundation

/// The placeholder name for a session created from a prompt: the first non-empty line, whitespace collapsed, at most
/// `maxWords` words and `maxLength` characters (cut on a word boundary, "…" when cut). Shared so the daemon and clients agree.
public enum PromptExcerpt {
    public static let fallback = "New Session"
    static let maxWords = 6
    static let maxLength = 40

    public static func make(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty } ?? ""
        guard !line.isEmpty else { return fallback }
        let words = line.split(separator: " ")
        var kept: [Substring] = []
        var length = 0
        for word in words.prefix(maxWords) {
            let added = (kept.isEmpty ? 0 : 1) + word.count
            if length + added > maxLength { break }
            kept.append(word)
            length += added
        }
        if kept.isEmpty { return String(line.prefix(maxLength)) + "…" }
        let result = kept.joined(separator: " ")
        return kept.count < words.count ? result + "…" : result
    }
}
