import Foundation

/// The prompt a session started on an issue begins with (#1617): the template `sessions.issuePrompt` and how it is filled.
public enum IssuePrompt {
    public static let defaultTemplate = "Work on {ref}: {title}\n{url}"
    public static let maxTemplateBytes = 8 * 1024
    /// A title comes from a tracker or a page: longer ones are cut.
    static let maxTitleLength = 300

    /// `text` as a template: nil when blank (the inherited one applies) or too long.
    public static func template(_ text: String) -> String? {
        guard text.utf8.count <= maxTemplateBytes, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// `template` (blank: the default) with its placeholders replaced in one pass: what a value contains is never read as
    /// a placeholder. `{n}`, `{ref}`, `{repo}`, `{title}`, `{url}`; any other `{word}` stays. A missing title or repository
    /// also takes the separator before it (`Work on #12: {title}` is `Work on #12`).
    public static func fill(_ template: String, item: WorkItem, title: String?) -> String {
        let template = self.template(template) ?? defaultTemplate
        let title = title.map(cleaned) ?? ""
        var filled = "", rest = template[...]
        while let match = rest.firstMatch(of: /\{(n|ref|repo|title|url)\}/) {
            filled += rest[..<match.range.lowerBound]
            let value = switch match.1 {
            case "n": item.number
            case "ref": item.reference
            case "repo": item.repository ?? ""
            case "title": title
            default: item.url
            }
            if value.isEmpty { filled = droppingSeparator(filled) }
            filled += value
            rest = rest[match.range.upperBound...]
        }
        return filled + rest
    }

    private static func droppingSeparator(_ text: String) -> String {
        guard let match = text.firstMatch(of: /[ \t]*[:\-–—][ \t]+$/) else { return text }
        return String(text[..<match.range.lowerBound])
    }

    /// One line, no control or format characters, bounded.
    private static func cleaned(_ title: String) -> String {
        let scalars = title.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: scalar == "\u{200D}" ? Character(scalar) : " "
            default: Character(scalar)
            }
        }
        return String(String(scalars).split(separator: " ").joined(separator: " ").prefix(maxTitleLength))
    }
}
