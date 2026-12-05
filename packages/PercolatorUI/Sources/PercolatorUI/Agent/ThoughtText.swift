import Foundation

/// What a thought says (#1291). Codex's reasoning summaries arrive as bold one-line headlines (`**Refining the
/// layout**`), a paragraph each: what the agent is doing, not reasoning to read. A thought of only those reads as one
/// line of headlines and its last one is the turn's live activity; any other thought is prose, its inline Markdown
/// drawn. Pure: the drawn layout, `ThinkingLine` and the activity row all read it.
enum ThoughtText {
    /// The thought's headlines, a repeat back to back once, when every paragraph is one; nil for prose or an empty
    /// thought. A headline still streaming (no closing `**` yet) counts, so a streamed thought reads as its final form.
    static func headlines(_ text: String) -> [String]? {
        var out: [String] = []
        for paragraph in paragraphs(text) {
            guard let headline = headline(paragraph) else {
                if paragraph == "**" { continue }  // the next headline's opening, streamed alone
                return nil
            }
            if out.last != headline { out.append(headline) }
        }
        return out.isEmpty ? nil : out
    }

    /// The thought's last headline paragraph, prose around it or not; nil without one.
    static func lastHeadline(_ text: String) -> String? {
        paragraphs(text).reversed().lazy.compactMap(headline).first
    }

    /// Headlines as one line.
    static func line(_ headlines: [String]) -> String { headlines.joined(separator: " · ") }

    /// Brief prose (Claude's summarized thinking, its progress notes) is at most this many characters.
    static let briefLimit = 400

    /// A thought shown as its own words, no toggle: only headlines, or one paragraph of at most `briefLimit` characters
    /// (Claude's summaries, #1291). A longer one (full thinking, Codex's detailed summaries) reads behind "Thought".
    static func isBrief(_ text: String) -> Bool {
        if headlines(text) != nil { return true }
        let paragraphs = paragraphs(text)
        return paragraphs.count == 1 && paragraphs[0].count <= briefLimit
    }

    /// The row shows the thought's words in the label's place, no toggle: only headlines (streaming or not), or brief
    /// once it has ended. A streaming prose thought stays `Thinking…` until it ends, so its words never show and then fold
    /// away when a second paragraph arrives.
    static func showsWords(_ text: String, isStreaming: Bool) -> Bool {
        headlines(text) != nil || !isStreaming && isBrief(text)
    }

    /// What the thought says the agent does, on one line, Markdown markers dropped: its last headline, a brief thought's
    /// words (lines joined); nil for an empty thought or long prose without a headline.
    static func summary(_ text: String) -> String? {
        let words: String?
        if let last = headlines(text)?.last {
            words = last
        } else if isBrief(text) {
            words = text
        } else {
            words = lastHeadline(text)
        }
        guard let words else { return nil }
        let plain = String(styled(words).characters).split(whereSeparator: \.isNewline).joined(separator: " ")
        return plain.isEmpty ? nil : plain
    }

    /// Longer thoughts (UTF-8 bytes) are drawn as typed: every streamed chunk parses again, and a thought can run to
    /// megabytes (#763).
    static let parseLimit = 64 * 1024

    /// The thought with its inline Markdown (strong, emphasis, code) interpreted and its whitespace kept; links are
    /// their words only (nothing to open past `LinkOpener`). As typed when it holds no marker, is past `parseLimit` or
    /// doesn't parse; an unclosed marker (still streaming) stays as typed.
    static func styled(_ text: String) -> AttributedString {
        guard text.utf8.count <= parseLimit, text.contains(where: { "*_`[".contains($0) }),
              var styled = try? AttributedString(
                  markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(text) }
        let linked = styled.runs.filter { $0.link != nil || $0.imageURL != nil }.map(\.range)
        for range in linked {
            styled[range].link = nil
            styled[range].imageURL = nil
        }
        return styled
    }

    /// Runs of non-blank lines, trimmed.
    private static func paragraphs(_ text: String) -> [String] {
        var out: [String] = []
        var current: [Substring] = []
        func flush() {
            if !current.isEmpty { out.append(current.joined(separator: "\n").trimmingCharacters(in: .whitespaces)) }
            current = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy(\.isWhitespace) { flush() } else { current.append(line) }
        }
        flush()
        return out
    }

    /// A paragraph that is one bold line (closing `**` optional): its words; else nil.
    private static func headline(_ paragraph: String) -> String? {
        guard paragraph.hasPrefix("**"), !paragraph.contains("\n") else { return nil }
        var inner = paragraph.dropFirst(2)
        if inner.hasSuffix("**") { inner = inner.dropLast(2) }
        guard !inner.contains("**") else { return nil }
        let words = inner.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }
}
