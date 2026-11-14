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
    /// A re-title's title (#612), before its reference label.
    static let maxRetitleLength = 40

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

    // MARK: Branch fallback (#612)

    /// Branches that say nothing about the work.
    static let defaultBranches: Set<String> = ["main", "master", "develop", "dev", "trunk"]
    static let maxBranchTitleWords = 3

    /// Words that, before a number, say it is an issue number (`fix-123-`, `issue-612-`, `gh-42-`), not a tracker key.
    private static let issueWords: Set<String> = [
        "fix", "bug", "bugfix", "hotfix", "feat", "feature", "issue", "issues", "gh", "chore", "refactor", "docs", "doc", "test", "task",
    ]

    /// A title from a branch name, no model involved: its last path component; a leading issue number (`596-`, also after
    /// an issue word: `fix-123-`) or tracker key (`eng-89-`) becomes the label (`#596`, `ENG-89`, as `finalTitle` adds it);
    /// a leading date (`2026-11-14-`) is dropped; up to 3 of the remaining words, each capitalized. Nil for a default
    /// branch or one with no words left.
    static func branchTitle(_ branch: String) -> String? {
        guard let last = branch.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init), !defaultBranches.contains(last.lowercased()) else { return nil }
        var tokens = last.split(whereSeparator: { "-_. ".contains($0) }).map(String.init)
        func isNumber(_ index: Int) -> Bool { tokens.indices.contains(index) && tokens[index].allSatisfy(\.isASCIIDigit) }
        var label: String?
        if isNumber(0), isNumber(1) {
            // A date or version, not an issue.
            while isNumber(0) { tokens.removeFirst() }
        } else if isNumber(0) {
            label = "#\(tokens[0])"
            tokens.removeFirst()
        } else if tokens.count >= 2, isNumber(1), issueWords.contains(tokens[0].lowercased()) {
            label = "#\(tokens[1])"
            tokens.removeFirst(2)
        } else if tokens.count >= 2, (2 ... 10).contains(tokens[0].count), tokens[0].allSatisfy(\.isASCIILetter), isNumber(1) {
            label = "\(tokens[0].uppercased())-\(tokens[1])"
            tokens.removeFirst(2)
        }
        let words = tokens.prefix(maxBranchTitleWords).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        guard !words.isEmpty else { return nil }
        let title = words.joined(separator: " ")
        return label.map { "\(title) (\($0))" } ?? title
    }

    /// Whether `branch` is the one the daemon made from `prompt` at create: exactly `prefix` (the config's `branchPrefix`)
    /// + `placeholderBranchSlug`, maybe with a `-2`… suffix. It only repeats the prompt, so it names nothing.
    static func isPlaceholderBranch(
        _ branch: String, prompt: String, references: [ReferenceConfig] = ResolvedAutoName.builtInReferences, prefix: String = ""
    ) -> Bool {
        let expected = prefix + placeholderBranchSlug(prompt: prompt, match: ReferenceMatcher.match(prompt, references: references))
        if branch == expected { return true }
        guard branch.hasPrefix(expected + "-") else { return false }
        let suffix = branch.dropFirst(expected.count + 1)
        return !suffix.isEmpty && suffix.allSatisfy(\.isASCIIDigit)
    }

    // MARK: Re-title checks (#612)

    /// Words a re-title doesn't use unless the person did: they echo the naming instructions or claim the work is done.
    private static let echoWords: Set<String> = [
        "session", "sessions", "title", "titles", "rename", "renamed", "retitle", "instruction", "instructions", "previous",
        "complete", "completed",
    ]
    /// Workflow and operations: a title about them names the agent's step, unless the person's own words bring them up.
    private static let workflowWords: Set<String> = [
        "board", "status", "pr", "prs", "pull", "ci", "commit", "commits", "push", "pushed", "merge", "merged", "rebase",
        "monitor", "monitoring", "subagent", "subagents", "workflow", "progress", "plan", "plans",
    ]

    /// A re-title answer worth applying: no echoed-instruction or workflow word the person never used, not the previous
    /// title again (without its label, any case: a placeholder kept says nothing new), and no reference id (`finalTitle`
    /// adds the label; `Issue #217 (#217)` must never happen).
    static func isAcceptableRetitle(_ title: String, personMessages: [String], previousTitle: String? = nil, label: String? = nil) -> Bool {
        let words = lowercaseWords(title)
        let personWords = Set(personMessages.flatMap(lowercaseWords))
        guard !words.contains(where: { (echoWords.contains($0) || workflowWords.contains($0)) && !personWords.contains($0) }) else { return false }
        if let label {
            let id = (label.hasPrefix("#") ? String(label.dropFirst()) : label).lowercased()
            if !id.isEmpty, title.lowercased().contains(id) { return false }
        }
        if var previous = previousTitle?.trimmingCharacters(in: .whitespaces) {
            if let label, previous.hasSuffix(" (\(label))") { previous = String(previous.dropLast(label.count + 3)) }
            if previous.lowercased() == title.lowercased() { return false }
        }
        return true
    }

    /// `title(_:)` cut to `maxRetitleLength` on a word boundary.
    static func retitleTitle(_ raw: String) -> String? {
        guard let title = title(raw) else { return nil }
        var result = ""
        for word in title.split(separator: " ") {
            let next = result.isEmpty ? String(word) : result + " " + word
            if next.count > maxRetitleLength {
                if result.isEmpty { result = String(next.prefix(maxRetitleLength)) }
                break
            }
            result = next
        }
        return result.isEmpty ? nil : result
    }

    private static func lowercaseWords(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIILetter: Bool { isASCII && isLetter }
}
