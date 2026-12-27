import Foundation
import PercolatorProtocol

/// The work item a first prompt is about (ADR 0066, #1616): a label for the session, never looked up here.
enum PromptWorkItem {
    /// The built-in issue reference when it is the whole prompt (`#12`) or its leading command's argument (`/cmd 12. Proceed`),
    /// as issue 12 of the project's GitHub repository, else of its GitLab or Forejo one (#1619; nil without any); else the
    /// one issue the prompt links to, however often. A number mentioned in a sentence, or links to two issues, name none. `references` = the project's
    /// (`ResolvedAutoName.matchReferences`): replacing the built-in one leaves only links.
    /// `projects` = the daemon's, whose remotes say which hosts run Forejo. `ghDefaults` = `WorktreeService.ghDefaults`, read only when a number needs a repository.
    static func item(
        in prompt: String, references: [ReferenceConfig], remotes: [GitRemote], projects: [Project] = [],
        ghDefaults: @Sendable () async -> [String: String] = { [:] }
    ) async -> WorkItem? {
        let prompt = NameNormalizer.withoutAttachmentTokens(prompt)
        if let match = ReferenceMatcher.match(prompt, references: references), match.reference == ResolvedAutoName.builtInReference,
           match.remainder.isEmpty || isCommandsArgument(match, in: prompt) {
            let github = remotes.filter { $0.key?.host == RemoteKey.defaultHost }
            guard !github.isEmpty else {
                return inGhsOrder(remotes).lazy.compactMap { WorkItemRecognizer.forgeItem(remote: $0, number: match.id) }.first
            }
            guard let repository = repository(of: github, ghDefaults: await ghDefaults()) else { return nil }
            return WorkItemRecognizer.github(owner: repository.owner, repository: repository.name, number: match.id)
        }
        return onlyLinkedItem(in: prompt, projects: projects)
    }

    /// `/cmd 12 …`, and not a path (`/tmp 12 files are left`).
    private static func isCommandsArgument(_ match: ReferenceMatch, in prompt: String) -> Bool {
        NameNormalizer.slashCommand(prompt) != nil && NameNormalizer.commandInstructions(prompt: prompt, match: match) != nil
    }

    /// The remote named `upstream`, `github` or `origin`, in that order, then the others by name.
    private static func inGhsOrder(_ remotes: [GitRemote]) -> [GitRemote] {
        let preferred = ["upstream", "github", "origin"]
        func rank(_ remote: GitRemote) -> Int { preferred.firstIndex(of: remote.name.lowercased()) ?? preferred.count }
        return remotes.sorted { (rank($0), $0.name) < (rank($1), $1.name) }
    }

    /// The GitHub repository `gh` reads an issue number in, so the item is the issue the namer looks up: the one
    /// `gh repo set-default` chose, else the first `inGhsOrder`.
    private static func repository(of github: [GitRemote], ghDefaults: [String: String]) -> GitHubAddress.Repository? {
        let remotes = inGhsOrder(github)
        let chosen = remotes.lazy.compactMap { remote in
            // `base` = the remote itself, else another repository (`owner/repo`), such as the fork's parent.
            ghDefaults[remote.name].flatMap { $0 == "base" ? remote.key : RemoteKey(parsing: $0) }
        }.first
        guard let key = chosen ?? remotes.first?.key, key.host == RemoteKey.defaultHost else { return nil }
        let parts = key.path.split(separator: "/").map(String.init)
        return parts.count == 2 ? GitHubAddress.Repository(owner: parts[0], name: parts[1]) : nil
    }

    /// What ends an address in prose or Markdown, besides whitespace and anything not ASCII (`”`, `…`, `。`): a copied address
    /// has those escaped.
    private static let delimiters: Set<Character> = ["<", ">", "\"", "'", "`", "(", ")", "[", "]", "{", "}"]

    private static func onlyLinkedItem(in prompt: String, projects: [Project]) -> WorkItem? {
        var found: WorkItem?
        var rest = prompt[...]
        while let start = rest.range(of: "https?://", options: [.regularExpression, .caseInsensitive]) {
            var link = rest[start.lowerBound...].prefix { $0.isASCII && !$0.isWhitespace && !delimiters.contains($0) }
            rest = rest[link.endIndex...]
            while let last = link.last, ".,;:!?*_|".contains(last) { link.removeLast() }
            guard let item = WorkItemRecognizer.item(for: String(link), projects: projects) else { continue }
            if let found, !found.isSameItem(as: item) { return nil }
            found = found ?? item
        }
        return found
    }
}
