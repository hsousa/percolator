import Foundation
import PercolatorProtocol

struct GeneratedName: Equatable, Sendable {
    var title: String
    var branch: String
}

/// Turns the one-shot's output (and a prompt, before there is any output) into session titles and branch names.
/// Everything the model says is untrusted text: a branch is only ever `[a-z0-9-]`, so it is safe for git whatever
/// it said (no `..`, `.lock`, leading dash or slash can survive); `branchPrefix` and `BranchNameRules` are applied
/// by the caller.
enum NameNormalizer {
    static let maxBranchLength = 40
    static let maxTitleLength = 60

    private struct Envelope: Decodable {
        var isError: Bool?
        var result: String?
        enum CodingKeys: String, CodingKey { case isError = "is_error", result }
    }

    private struct Inner: Decodable {
        var title: String
        var branch: String
    }

    /// `{result, is_error}` from `claude -p --output-format json`; `result` holds a `{"title","branch"}` object,
    /// possibly in a code fence or between prose. Nil for anything else, an error, or a field that normalizes to nothing.
    static func parse(oneShotOutput: Data) -> GeneratedName? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: oneShotOutput),
              envelope.isError != true, let result = envelope.result,
              let open = result.firstIndex(of: "{"), let close = result.lastIndex(of: "}"), open < close,
              let inner = try? JSONDecoder().decode(Inner.self, from: Data(result[open ... close].utf8)),
              let name = generated(title: inner.title, branch: inner.branch)
        else { return nil }
        return name
    }

    /// A model's raw title and branch normalized (`title(_:)`, `branch(_:)`); nil when either normalizes to nothing.
    static func generated(title rawTitle: String, branch rawBranch: String) -> GeneratedName? {
        guard let title = title(rawTitle), let branch = branch(rawBranch) else { return nil }
        return GeneratedName(title: title, branch: branch)
    }

    /// Lowercase `[a-z0-9-]`, dashes collapsed and trimmed, at most 40 characters. Nil when nothing is left.
    static func branch(_ raw: String) -> String? {
        var result = ""
        for scalar in raw.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x61 ... 0x7A, 0x30 ... 0x39: result.unicodeScalars.append(scalar)
            default: if !result.hasSuffix("-") { result.append("-") }
            }
        }
        let cut = String(trimmingDashes(result).prefix(maxBranchLength))
        let trimmed = trimmingDashes(cut)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let doubleQuotes: Set<Character> = ["\"", "`", "\u{201C}", "\u{201D}"]
    private static let singleQuotes: Set<Character> = ["'", "\u{2018}", "\u{2019}"]

    /// No double quotes or backticks, single quotes only inside a word (`Don't` keeps its apostrophe, `'Fix it'` loses
    /// its quotes), whitespace collapsed, no trailing `.!?`, the first letter capitalized and every other letter in the
    /// model's casing (`Group Projects by Folder` survives), at most 60 characters cut on a word boundary. Nil when
    /// nothing is left.
    static func title(_ raw: String) -> String? {
        let unquoted = raw.filter { !doubleQuotes.contains($0) }
        let words = unquoted.split(whereSeparator: \.isWhitespace).compactMap { word -> Substring? in
            var word = word
            while let first = word.first, singleQuotes.contains(first) { word = word.dropFirst() }
            while let last = word.last, singleQuotes.contains(last) { word = word.dropLast() }
            return word.isEmpty ? nil : word
        }
        var text = words.joined(separator: " ")
        while let last = text.last, ".!? ".contains(last) { text.removeLast() }
        if let firstLetter = text.firstIndex(where: \.isLetter) {
            text.replaceSubrange(firstLetter ... firstLetter, with: text[firstLetter].uppercased())
        }
        var title = ""
        for word in text.split(separator: " ") {
            let next = title.isEmpty ? String(word) : title + " " + word
            if next.count > maxTitleLength {
                if title.isEmpty { title = String(next.prefix(maxTitleLength)) }
                break
            }
            title = next
        }
        while let last = title.last, ".!? ".contains(last) { title.removeLast() }
        return title.isEmpty ? nil : title
    }

    /// The session's name before the one-shot answers: the prompt excerpt, or with a reference the excerpt of what is
    /// left plus ` (label)`; a reference with nothing else is `Issue #209` (`label` alone when it has no `#`).
    static func placeholderName(prompt: String, match: ReferenceMatch?) -> String {
        guard let match else { return PromptExcerpt.make(prompt) }
        let rest = withoutLeadingCommand(match.remainder)
        if rest.isEmpty { return match.label.hasPrefix("#") ? "Issue \(match.label)" : match.label }
        return "\(PromptExcerpt.make(rest)) (\(match.label))"
    }

    /// The branch slug before the one-shot answers (no `branchPrefix`): `<id>-<excerpt>` with a reference.
    static func placeholderBranchSlug(prompt: String, match: ReferenceMatch?) -> String {
        let text: String
        if let match {
            let rest = withoutLeadingCommand(match.remainder)
            text = "\(match.id) " + (rest.isEmpty ? "issue" : withoutEllipsis(PromptExcerpt.make(rest)))
        } else {
            text = withoutEllipsis(PromptExcerpt.make(prompt))
        }
        return branch(text) ?? "session"
    }

    /// The generated title with ` (label)` unless it already ends with it.
    static func finalTitle(_ generated: String, match: ReferenceMatch?) -> String {
        guard let match else { return generated }
        let suffix = " (\(match.label))"
        return generated.hasSuffix(suffix) ? generated : generated + suffix
    }

    /// The generated branch with `<id lowercased>-` in front unless it already starts with it.
    static func finalBranch(_ generated: String, match: ReferenceMatch?) -> String {
        guard let match, let id = branch(match.id) else { return generated }
        return generated == id || generated.hasPrefix(id + "-") ? generated : "\(id)-\(generated)"
    }

    private static func trimmingDashes(_ text: String) -> String {
        var result = Substring(text)
        while result.first == "-" { result = result.dropFirst() }
        while result.last == "-" { result = result.dropLast() }
        return String(result)
    }

    private static func withoutEllipsis(_ text: String) -> String {
        text.hasSuffix("…") ? String(text.dropLast()) : text
    }

    /// A command's arguments that name nothing by themselves: empty, or one token holding a digit (`217`, `#217`,
    /// `ABC-123`): an issue reference, not words to name a session after (#303).
    static func isBareReference(_ arguments: String) -> Bool {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return !trimmed.contains(where: \.isWhitespace) && trimmed.contains(where: \.isNumber)
    }

    /// `text` without a leading slash command (`/ptr:issue rest` is `rest`; the command alone is empty).
    static func withoutLeadingCommand(_ text: String) -> String {
        guard text.hasPrefix("/") else { return text }
        let words = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        return words.count > 1 ? String(words[1]) : ""
    }
}
