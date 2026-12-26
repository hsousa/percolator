import Foundation
import os
import PercolatorProtocol

/// What a github.com URL points at. The pieces become `gh api` arguments: every one is validated (`GitHubAddress`).
enum GitHubTarget: Equatable {
    case repo(owner: String, repo: String)
    /// `/issues/n` and `/pull/n` alike: the issues endpoint answers both.
    case issue(owner: String, repo: String, number: Int)
    case commit(owner: String, repo: String, sha: String)

    static func parse(_ url: URL) -> GitHubTarget? {
        // A Project's side panel shows an issue (#1616).
        if let panel = GitHubAddress.projectPanelIssue(of: url) {
            return .issue(owner: panel.repository.owner, repo: panel.repository.name, number: panel.number)
        }
        guard let parts = GitHubAddress.segments(of: url), parts.count >= 2,
              let repository = GitHubAddress.Repository(owner: parts[0], name: parts[1]) else { return nil }
        let owner = repository.owner, repo = repository.name
        if parts.count == 2 { return .repo(owner: owner, repo: repo) }
        guard parts.count >= 4 else { return nil }
        switch parts[2] {
        case "issues", "pull":
            guard let number = GitHubAddress.number(parts[3]) else { return nil }
            return .issue(owner: owner, repo: repo, number: number)
        case "commit":
            guard parts.count == 4, parts[3].wholeMatch(of: /[0-9a-fA-F]{7,40}/) != nil else { return nil }
            return .commit(owner: owner, repo: repo, sha: parts[3])
        default:
            return nil
        }
    }

    var apiPath: String {
        switch self {
        case let .repo(owner, repo): "repos/\(owner)/\(repo)"
        case let .issue(owner, repo, number): "repos/\(owner)/\(repo)/issues/\(number)"
        case let .commit(owner, repo, sha): "repos/\(owner)/\(repo)/commits/\(sha)"
        }
    }

    var logKind: String {
        switch self {
        case .repo: "repo"
        case .issue: "issue"
        case .commit: "commit"
        }
    }
}

/// Previews github.com links through the user's `gh` (so private repos work with their login). No `gh` is not a match (the
/// generic provider takes over); a `gh` failure is `previewUnavailable`, never a fall-through.
struct GitHubLinkProvider: LinkPreviewProvider {
    static let timeout: Duration = .seconds(5)
    static let maxOutputBytes = 256 * 1024
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "linkPreview")

    let runner: any CommandRunning
    let environment: @Sendable () async -> [String: String]
    /// `linkPreviews.ghBinaryPath`: an absolute path, nil = look `gh` up on PATH. A relative or missing one = not matched.
    let binaryPath: @Sendable () -> String?
    let now: @Sendable () -> Date

    init(
        runner: any CommandRunning, environment: @escaping @Sendable () async -> [String: String],
        binaryPath: @escaping @Sendable () -> String?, now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.runner = runner
        self.environment = environment
        self.binaryPath = binaryPath
        self.now = now
    }

    func preview(for url: URL) async throws -> LinkPreview? {
        guard let target = GitHubTarget.parse(url) else { return nil }
        let environment = await environment()
        let executable: URL? = if let configured = binaryPath() {
            // Strictly absolute (after `~`): a bare name would be looked up on PATH, which the setting is not for.
            (configured as NSString).expandingTildeInPath.hasPrefix("/")
                ? ReferenceResolver.executable(configured, environment: environment) : nil
        } else {
            ReferenceResolver.executable("gh", environment: environment)
        }
        var isDirectory: ObjCBool = false
        // A directory passes isExecutableFile; it is not a `gh`.
        guard let executable, FileManager.default.fileExists(atPath: executable.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        let host = url.host() ?? "?"
        let result: CommandResult
        do {
            // currentDirectory nil: the answer must not depend on where the daemon runs.
            result = try await runner.run(
                executable, arguments: ["api", "--hostname", "github.com", "--method", "GET", target.apiPath],
                currentDirectory: nil, environment: environment, timeout: Self.timeout
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.info("gh failed for \(host, privacy: .public) \(target.logKind, privacy: .public)")
            throw Self.unavailable("gh failed")
        }
        guard result.status == 0 else {
            Self.logger.info("gh exit \(result.status) for \(host, privacy: .public) \(target.logKind, privacy: .public)")
            throw Self.unavailable("gh exited \(result.status)")
        }
        guard result.stdout.utf8.count <= Self.maxOutputBytes else { throw Self.unavailable("gh output too large") }
        return try decode(target, Data(result.stdout.utf8), url: url)
    }

    static func unavailable(_ message: String) -> ProtocolError { ProtocolError(code: .previewUnavailable, message: message) }

    // MARK: Decoding

    private struct User: Decodable { let login: String? }
    private struct PullRef: Decodable { let mergedAt: Date? }
    private struct Issue: Decodable {
        let title: String
        let number: Int
        let state: String
        let user: User?
        let createdAt: Date?
        let body: String?
        let draft: Bool?
        let pullRequest: PullRef?
    }
    private struct Repo: Decodable {
        let fullName: String
        let description: String?
        let pushedAt: Date?
        let owner: User?
    }
    private struct Commit: Decodable {
        struct Person: Decodable {
            let name: String?
            let date: Date?
        }
        struct Inner: Decodable {
            let message: String
            let author: Person?
        }
        let sha: String
        let author: User?
        let commit: Inner
    }

    private func decode(_ target: GitHubTarget, _ data: Data, url: URL) throws -> LinkPreview {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            switch target {
            case let .issue(owner, repo, _):
                let issue = try decoder.decode(Issue.self, from: data)
                let state: LinkPreviewState = if issue.pullRequest?.mergedAt != nil {
                    .merged
                } else if issue.draft == true {
                    .draft
                } else {
                    issue.state == "open" ? .open : .closed
                }
                return try make(url: url, Fields(
                    kind: issue.pullRequest != nil ? .githubPullRequest : .githubIssue, title: issue.title,
                    subtitle: "\(owner)/\(repo)", detail: issue.body.flatMap { PlainText.excerpt($0, limit: 300) },
                    number: issue.number, state: state, author: issue.user?.login, date: issue.createdAt
                ))
            case .repo:
                let repo = try decoder.decode(Repo.self, from: data)
                return try make(url: url, Fields(
                    kind: .githubRepo, title: repo.fullName,
                    detail: repo.description.flatMap { PlainText.excerpt($0, limit: 300) },
                    author: repo.owner?.login, date: repo.pushedAt
                ))
            case let .commit(owner, repo, _):
                let commit = try decoder.decode(Commit.self, from: data)
                let firstLine = commit.commit.message.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .first.map(String.init) ?? ""
                return try make(url: url, Fields(
                    kind: .githubCommit, title: firstLine, subtitle: "\(owner)/\(repo) @ \(commit.sha.prefix(7))",
                    author: commit.author?.login ?? commit.commit.author?.name, date: commit.commit.author?.date
                ))
            }
        } catch let error as ProtocolError {
            throw error
        } catch {
            throw Self.unavailable("unreadable gh answer")
        }
    }

    /// What a decoded payload contributes to the preview.
    private struct Fields {
        var kind: LinkPreviewKind
        var title: String
        var subtitle: String?
        var detail: String?
        var number: Int?
        var state: LinkPreviewState?
        var author: String?
        var date: Date?
    }

    private func make(url: URL, _ fields: Fields) throws -> LinkPreview {
        let trimmed = String(fields.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !trimmed.isEmpty else { throw Self.unavailable("unreadable gh answer") }
        return LinkPreview(
            url: url.absoluteString, kind: fields.kind, title: trimmed, subtitle: fields.subtitle, detail: fields.detail,
            number: fields.number, state: fields.state, author: fields.author, date: fields.date, fetchedAt: now()
        )
    }
}
