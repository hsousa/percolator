import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct GitHubTargetTests {
    @Test(arguments: [
        ("https://github.com/acme/widgets", GitHubTarget.repo(owner: "acme", repo: "widgets")),
        ("https://github.com/acme/widgets/", .repo(owner: "acme", repo: "widgets")),
        ("https://www.github.com/acme/widgets", .repo(owner: "acme", repo: "widgets")),
        ("https://github.com/acme/widgets.git", .repo(owner: "acme", repo: "widgets")),
        ("https://github.com/acme/widgets.git/issues/42", .issue(owner: "acme", repo: "widgets", number: 42)),
        ("https://github.com/acme/widgets/issues/42", .issue(owner: "acme", repo: "widgets", number: 42)),
        ("https://github.com/acme/widgets/pull/42", .issue(owner: "acme", repo: "widgets", number: 42)),
        ("https://github.com/acme/widgets/pull/42/files", .issue(owner: "acme", repo: "widgets", number: 42)),
        ("https://github.com/acme/widgets/commit/abc1234", .commit(owner: "acme", repo: "widgets", sha: "abc1234")),
        ("https://github.com/acme/widgets/commit/0123456789abcdef0123456789abcdef01234567",
         .commit(owner: "acme", repo: "widgets", sha: "0123456789abcdef0123456789abcdef01234567")),
    ])
    func matches(_ raw: String, _ expected: GitHubTarget) {
        #expect(GitHubTarget.parse(URL(string: raw)!) == expected)
    }

    /// A Project's side panel is its issue (#1616), however the `|` is written.
    @Test(arguments: [
        "https://github.com/orgs/acme/projects/3/views/1?pane=issue&itemId=9&issue=acme%7Cwidgets%7C42",
        "https://github.com/users/ada/projects/3?pane=issue&itemId=9&issue=acme|widgets|42",
        "https://github.com/orgs/acme/projects/3?filterQuery=a|b&pane=issue&issue=acme%7Cwidgets%7C42",
    ])
    func aProjectsSidePanelIsItsIssue(_ raw: String) throws {
        #expect(GitHubTarget.parse(try LinkPreviewURL.normalized(raw)) == .issue(owner: "acme", repo: "widgets", number: 42))
        #expect(GitHubTarget.parse(URL(string: "https://github.com/orgs/acme/projects/3?pane=issue&itemId=9")!) == nil)
    }

    @Test func acceptsExplicitPort443Only() {
        #expect(GitHubTarget.parse(URL(string: "https://github.com:443/a/b/issues/1")!) == .issue(owner: "a", repo: "b", number: 1))
        #expect(GitHubTarget.parse(URL(string: "https://github.com:444/a/b/issues/1")!) == nil)
    }

    @Test(arguments: [
        "http://github.com/a/b", "https://gist.github.com/a/b", "https://github.com/a/b/blob/main/x", "https://github.com/a/b/issues/0",
        "https://github.com/a/b/issues/01", "https://github.com/a/b/issues/12345678901", "https://github.com/-a/b",
        "https://github.com/a/../issues/1", "https://github.com/a/./x", "https://github.com/a/b%2Fc/issues/1",
        "https://github.com/a/b/commit/xyz", "https://github.com/a/b/commit/abc12", "https://github.com/orgs/x", "https://github.com/a",
        "https://github.com:8443/a/b", "https://evil.com/a/b", "https://github.com/a/b/issues", "https://github.com/a/b/issues/x", "https://github.com/a/.git",
    ])
    func rejects(_ raw: String) {
        #expect(GitHubTarget.parse(URL(string: raw)!) == nil)
    }

    @Test func apiPaths() {
        #expect(GitHubTarget.repo(owner: "o", repo: "r").apiPath == "repos/o/r")
        #expect(GitHubTarget.issue(owner: "o", repo: "r", number: 5).apiPath == "repos/o/r/issues/5")
        #expect(GitHubTarget.commit(owner: "o", repo: "r", sha: "abc1234").apiPath == "repos/o/r/commits/abc1234")
    }
}

@Suite(.timeLimit(.minutes(1))) struct GitHubLinkProviderTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let env = ["PATH": "/nonexistent", "HOME": "/h"]

    static func fixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/github/\(name).json")
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func date(_ iso: String) -> Date? { ISO8601DateFormatter().date(from: iso) }

    /// A temp dir holding an executable `gh` stub.
    struct StubBinary {
        let dir: URL
        var gh: URL { dir.appending(path: "gh") }
        init() throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "gh-stub-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FakeExecutable.install("#!/bin/sh\n", at: gh)
        }
        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    static func provider(_ runner: StubRunner, binary: String?, environment: [String: String] = env) -> GitHubLinkProvider {
        GitHubLinkProvider(runner: runner, environment: { environment }, binaryPath: { binary }, now: { now })
    }

    func preview(_ name: String, url: String) async throws -> (LinkPreview, StubRunner) {
        let stub = try StubBinary()
        defer { stub.remove() }
        let runner = StubRunner(status: 0, stdout: try Self.fixture(name))
        let result = try await Self.provider(runner, binary: stub.gh.path).preview(for: URL(string: url)!)
        return (try #require(result), runner)
    }

    @Test func issue() async throws {
        let (p, runner) = try await preview("issue", url: "https://github.com/acme/widgets/issues/42")
        #expect(p.kind == .githubIssue)
        #expect(p.title == "Crash when saving")
        #expect(p.number == 42)
        #expect(p.state == .open)
        #expect(p.author == "ada")
        #expect(p.subtitle == "acme/widgets")
        #expect(p.detail == "Steps Open the app and save. See docs.")
        #expect(p.date == Self.date("2026-10-01T12:30:00Z"))
        #expect(p.fetchedAt == Self.now)
        #expect(p.url == "https://github.com/acme/widgets/issues/42")
        let call = try #require(runner.calls.first)
        #expect(call.arguments == ["api", "--hostname", "github.com", "--method", "GET", "repos/acme/widgets/issues/42"])
        #expect(call.timeout == .seconds(5))
        #expect(call.environment == Self.env)
    }

    @Test func aProjectsSidePanelShowsTheIssuesCard() async throws {
        let (p, runner) = try await preview("issue", url: "https://github.com/orgs/acme/projects/3?pane=issue&itemId=9&issue=acme%7Cwidgets%7C42")
        #expect(p.kind == .githubIssue && p.number == 42 && p.title == "Crash when saving" && p.subtitle == "acme/widgets")
        #expect(runner.calls.first?.arguments.last == "repos/acme/widgets/issues/42")
    }

    @Test(arguments: [("pull-open", LinkPreviewState.open), ("pull-merged", .merged), ("pull-draft", .draft)])
    func pullRequestStates(_ name: String, _ state: LinkPreviewState) async throws {
        let (p, _) = try await preview(name, url: "https://github.com/acme/widgets/pull/7")
        #expect(p.kind == .githubPullRequest)
        #expect(p.state == state)
    }

    @Test func closedUnmergedPullRequest() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let json = #"{"number":1,"title":"T","state":"closed","draft":false,"pull_request":{"merged_at":null}}"#
        let result = try await Self.provider(StubRunner(status: 0, stdout: json), binary: stub.gh.path)
            .preview(for: URL(string: "https://github.com/a/b/pull/1")!)
        #expect(result?.state == .closed)
        #expect(result?.detail == nil)
        #expect(result?.author == nil)
    }

    @Test func mergedPullRequestWithNullBody() async throws {
        let (p, _) = try await preview("pull-merged", url: "https://github.com/acme/widgets/pull/8")
        #expect(p.detail == nil)
    }

    @Test func repo() async throws {
        let (p, runner) = try await preview("repo", url: "https://github.com/acme/widgets")
        #expect(p.kind == .githubRepo)
        #expect(p.title == "acme/widgets")
        #expect(p.subtitle == nil)
        #expect(p.detail == "All the widgets")
        #expect(p.author == "acme")
        #expect(p.date == Self.date("2026-10-20T10:00:00Z"))
        #expect(runner.calls.first?.arguments.last == "repos/acme/widgets")
    }

    @Test func commit() async throws {
        let (p, runner) = try await preview("commit", url: "https://github.com/acme/widgets/commit/abc1234")
        #expect(p.kind == .githubCommit)
        #expect(p.title == "Fix the thing")
        #expect(p.subtitle == "acme/widgets @ abc1234")
        #expect(p.author == "ada")
        #expect(p.number == nil)
        #expect(p.detail == nil)
        #expect(p.date == Self.date("2026-10-10T07:00:00Z"))
        #expect(runner.calls.first?.arguments.last == "repos/acme/widgets/commits/abc1234")
    }

    @Test func commitAuthorFallsBackToTheGitName() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let json = #"{"sha":"abc1234def","author":null,"commit":{"message":"M","author":{"name":"Ada L","date":"2026-10-10T07:00:00Z"}}}"#
        let result = try await Self.provider(StubRunner(status: 0, stdout: json), binary: stub.gh.path)
            .preview(for: URL(string: "https://github.com/a/b/commit/abc1234def")!)
        #expect(result?.author == "Ada L")
    }

    @Test func titleIsCapped() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let json = #"{"number":1,"title":"\#(String(repeating: "x", count: 500))","state":"open"}"#
        let result = try await Self.provider(StubRunner(status: 0, stdout: json), binary: stub.gh.path)
            .preview(for: URL(string: "https://github.com/a/b/issues/1")!)
        #expect(result?.title.count == 200)
    }

    @Test func existingBinaryPathIsUsed() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let runner = StubRunner(status: 0, stdout: try Self.fixture("repo"))
        _ = try await Self.provider(runner, binary: stub.gh.path).preview(for: URL(string: "https://github.com/a/b")!)
        #expect(runner.calls.first?.executable.path == stub.gh.path)
    }

    @Test func missingBinaryPathIsNotMatched() async throws {
        let runner = StubRunner(status: 0, stdout: "{}")
        let result = try await Self.provider(runner, binary: "/no/such/gh").preview(for: URL(string: "https://github.com/a/b")!)
        #expect(result == nil)
        #expect(runner.calls.isEmpty)
    }

    @Test func relativeBinaryPathIsNotMatched() async throws {
        let runner = StubRunner(status: 0, stdout: "{}")
        #expect(try await Self.provider(runner, binary: "gh-relative/gh").preview(for: URL(string: "https://github.com/a/b")!) == nil)
    }

    @Test func bareBinaryNameIsNotLookedUpOnPath() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        try FileManager.default.copyItem(at: stub.gh, to: stub.dir.appending(path: "gh2"))
        let runner = StubRunner(status: 0, stdout: "{}")
        let provider = Self.provider(runner, binary: "gh2", environment: ["PATH": stub.dir.path])
        #expect(try await provider.preview(for: URL(string: "https://github.com/a/b")!) == nil)
        #expect(runner.calls.isEmpty)
    }

    @Test func noConfiguredBinaryAndNoGhOnPathIsNotMatched() async throws {
        let runner = StubRunner(status: 0, stdout: "{}")
        #expect(try await Self.provider(runner, binary: nil).preview(for: URL(string: "https://github.com/a/b")!) == nil)
        #expect(runner.calls.isEmpty)
    }

    @Test func ghFoundOnPathIsUsed() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let runner = StubRunner(status: 0, stdout: try Self.fixture("repo"))
        let provider = Self.provider(runner, binary: nil, environment: ["PATH": stub.dir.path])
        #expect(try await provider.preview(for: URL(string: "https://github.com/a/b")!) != nil)
        #expect(runner.calls.first?.executable.lastPathComponent == "gh")
    }

    @Test func nonGitHubURLRunsNothing() async throws {
        let runner = StubRunner(status: 0, stdout: "{}")
        #expect(try await Self.provider(runner, binary: "/x/gh").preview(for: URL(string: "https://example.com/a/b")!) == nil)
        #expect(runner.calls.isEmpty)
    }

    private func expectUnavailable(_ runner: StubRunner) async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        do {
            _ = try await Self.provider(runner, binary: stub.gh.path).preview(for: URL(string: "https://github.com/a/b/issues/1")!)
            Issue.record("expected previewUnavailable")
        } catch let error as ProtocolError {
            #expect(error.code == .previewUnavailable)
        }
    }

    @Test func nonZeroExitIsUnavailable() async throws {
        try await expectUnavailable(StubRunner(status: 1, stdout: ""))
    }

    @Test func timeoutIsUnavailable() async throws {
        try await expectUnavailable(StubRunner { throw CommandTimedOut(timeout: .seconds(5)) })
    }

    @Test func oversizedOutputIsUnavailable() async throws {
        let filler = String(repeating: "x", count: GitHubLinkProvider.maxOutputBytes)
        try await expectUnavailable(StubRunner(status: 0, stdout: #"{"number":1,"title":"T","state":"open","body":"\#(filler)"}"#))
    }

    @Test func invalidJSONIsUnavailable() async throws {
        try await expectUnavailable(StubRunner(status: 0, stdout: "not json"))
    }

    @Test func missingTitleIsUnavailable() async throws {
        try await expectUnavailable(StubRunner(status: 0, stdout: #"{"number":1,"state":"open"}"#))
    }

    @Test func whitespaceOnlyTitleIsUnavailable() async throws {
        try await expectUnavailable(StubRunner(status: 0, stdout: #"{"number":1,"title":"   ","state":"open"}"#))
    }

    @Test func commitWithEmptyFirstLineIsUnavailable() async throws {
        let json = #"{"sha":"abc1234def","commit":{"message":"\nbody","author":null}}"#
        let stub = try StubBinary()
        defer { stub.remove() }
        do {
            _ = try await Self.provider(StubRunner(status: 0, stdout: json), binary: stub.gh.path)
                .preview(for: URL(string: "https://github.com/a/b/commit/abc1234def")!)
            Issue.record("expected previewUnavailable")
        } catch let error as ProtocolError {
            #expect(error.code == .previewUnavailable)
        }
    }

    @Test func commitTitleDropsCarriageReturn() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let json = #"{"sha":"abc1234def","commit":{"message":"Fix it\r\n\r\nbody","author":null}}"#
        let result = try await Self.provider(StubRunner(status: 0, stdout: json), binary: stub.gh.path)
            .preview(for: URL(string: "https://github.com/a/b/commit/abc1234def")!)
        #expect(result?.title == "Fix it")
    }

    @Test func directoryBinaryPathIsNotMatched() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let runner = StubRunner(status: 0, stdout: "{}")
        #expect(try await Self.provider(runner, binary: stub.dir.path).preview(for: URL(string: "https://github.com/a/b")!) == nil)
        #expect(runner.calls.isEmpty)
    }

    @Test func cancellationPropagates() async throws {
        let stub = try StubBinary()
        defer { stub.remove() }
        let runner = StubRunner { throw CancellationError() }
        await #expect(throws: CancellationError.self) {
            _ = try await Self.provider(runner, binary: stub.gh.path).preview(for: URL(string: "https://github.com/a/b/issues/1")!)
        }
    }
}
