import Foundation

/// A code block's two header toggles (#859): Wrap (long lines wrap at the block's width instead of scrolling sideways)
/// and, on Markdown fences, Preview (the block's content rendered as transcript prose). Each is per block, kept in
/// client memory (`TranscriptRowState` flags under `key`), never persisted or sent.
enum CodeBlockOptions {
    enum Control: String, CaseIterable, Sendable {
        case wrap, preview
    }

    /// Fence tags that read as prose: wrapped by default. Code and unlabelled fences (often trees or tables) scroll.
    private static let proseLanguages: Set<String> = ["markdown", "md", "text", "txt", "plain", "plaintext"]

    static let infix = "#code-"

    private static func tag(_ language: String?) -> String? {
        let tag = language?.trimmingCharacters(in: .whitespaces).lowercased()
        return tag?.isEmpty == false ? tag : nil
    }

    static func wrapsByDefault(language: String?) -> Bool {
        tag(language).map(proseLanguages.contains) ?? false
    }

    /// Preview / Source is offered on Markdown fences only.
    static func offersPreview(language: String?) -> Bool {
        guard let tag = tag(language) else { return false }
        return tag == "md" || tag == "markdown"
    }

    /// The `TranscriptRowState` key of a block's toggle: the row, the block's index among the row's blocks.
    static func key(row: String, block: Int, _ control: Control) -> String {
        row + infix + String(block) + "-" + control.rawValue
    }

    /// The row a block-toggle key belongs to (`TranscriptRowState.owner(ofKey:)`); nil: not such a key.
    static func row(ofKey key: String) -> String? {
        guard let range = key.range(of: infix, options: .backwards) else { return nil }
        let rest = key[range.upperBound...].split(separator: "-", omittingEmptySubsequences: false)
        guard rest.count == 2, Int(rest[0]) != nil, Control(rawValue: String(rest[1])) != nil else { return nil }
        return String(key[..<range.lowerBound])
    }
}
