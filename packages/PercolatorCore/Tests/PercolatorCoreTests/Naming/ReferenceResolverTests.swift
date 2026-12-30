import Foundation
import Testing
@testable import PercolatorCore

/// The configured resolver command (`sessions.autoName.references[].resolve`): an explicit argv, `{id}` substituted, run
/// with a deadline in the session's workspace; only its first line counts, and anything odd is nil (the namer falls back).
@Suite(.timeLimit(.minutes(1))) struct ReferenceResolverTests {
    struct Rig {
        let temp: TempDir
        let bin: URL
        let workspace: URL

        init() throws {
            temp = try TempDir()
            bin = temp.url.appending(path: "bin", directoryHint: .isDirectory)
            workspace = temp.url.appending(path: "workspace", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        }

        /// An executable `/bin/sh` script named `name` in `bin`.
        @discardableResult
        func script(named name: String = "resolve", _ body: String) throws -> URL {
            let url = bin.appending(path: name)
            try FakeExecutable.install("#!/bin/sh\n\(body)\n", at: url)
            return url
        }

        func resolver(timeout: Duration = .seconds(40), clock: any Clock<Duration> = ContinuousClock()) -> ReferenceResolver {
            let path = bin.path + ":/usr/bin:/bin"
            let home = temp.url.path
            return ReferenceResolver(runner: ProcessRunner(clock: clock), environment: { ["PATH": path, "HOME": home] }, timeout: timeout)
        }

        var marker: URL { temp.url.appending(path: "ran") }
    }

    @Test func theIDIsSubstitutedIntoEveryArgumentAndTheFirstLineAnswers() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let script = try r.script(#"printf '%s|%s\n' "$1" "$2""#)
        let title = await r.resolver().resolve([script.path, "{id}", "issue-{id}-{id}"], id: "209", in: r.workspace)
        #expect(title == "209|issue-209-209")
    }

    @Test func aBareCommandIsFoundOnThePathAndRunsInTheWorkspace() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.script(named: "issue-title", #"echo "$(pwd) $1""#)
        let title = await r.resolver().resolve(["issue-title", "{id}"], id: "ENG-42", in: r.workspace)
        #expect(title == "\(r.workspace.path) ENG-42")
    }

    @Test func onlyTheFirstTrimmedLineCounts() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let script = try r.script(#"printf '\n   Fix the sync  \nsecond line\nthird\n'"#)
        #expect(await r.resolver().resolve([script.path], id: "1", in: r.workspace) == "Fix the sync")
    }

    @Test func controlCharactersAreDropped() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let script = try r.script(#"printf 'Fix\033[31m the\007 sync\n'"#)
        #expect(await r.resolver().resolve([script.path], id: "1", in: r.workspace) == "Fix[31m the sync")
    }

    @Test func oversizedOutputIsCappedAtFourKiB() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let script = try r.script(#"head -c 10000 /dev/zero | tr '\0' 'a'; printf '\nsecond\n'"#)
        let title = try #require(await r.resolver().resolve([script.path], id: "1", in: r.workspace))
        #expect(title.utf8.count == ReferenceResolver.maxOutputBytes)
        #expect(title.allSatisfy { $0 == "a" })
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowResolverTimesOutToNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        // Outlives the time limit: only the timeout, fired by advancing the clock, can end it in time (#402).
        let script = try r.script("sleep 600; echo late")
        let clock = ManualClock()
        async let title = r.resolver(timeout: .milliseconds(500), clock: clock).resolve([script.path], id: "1", in: r.workspace)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        #expect(await title == nil)
    }

    @Test func aNonZeroExitIsNilEvenWithOutput() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let script = try r.script("echo 'Not found'; exit 1")
        #expect(await r.resolver().resolve([script.path], id: "1", in: r.workspace) == nil)
    }

    @Test func emptyOrBlankOutputIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let empty = try r.script(named: "empty", "exit 0")
        let blank = try r.script(named: "blank", #"printf '  \n\t\n'"#)
        #expect(await r.resolver().resolve([empty.path], id: "1", in: r.workspace) == nil)
        #expect(await r.resolver().resolve([blank.path], id: "1", in: r.workspace) == nil)
    }

    @Test func aMissingCommandOrEmptyArgvIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        #expect(await r.resolver().resolve(["no-such-resolver", "{id}"], id: "1", in: r.workspace) == nil)
        #expect(await r.resolver().resolve([r.bin.appending(path: "missing").path], id: "1", in: r.workspace) == nil)
        #expect(await r.resolver().resolve([], id: "1", in: r.workspace) == nil)
        #expect(await r.resolver().resolve([""], id: "1", in: r.workspace) == nil)
    }

    /// No shell is involved, but an id is still only ever a plain token: shell syntax, spaces, or a leading dash (an
    /// option to the resolver) never reach the command at all.
    @Test func aHostileIDNeverRunsTheCommand() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let script = try r.script(#"touch "\#(r.marker.path)"; echo "$1""#)
        for id in ["1; touch /tmp/x", "$(touch x)", "`id`", "-rf", "--help", "a b", "", "1\n2", "..", "x/../y"] {
            #expect(await r.resolver().resolve([script.path, "{id}"], id: id, in: r.workspace) == nil, "\(id)")
        }
        #expect(!FileManager.default.fileExists(atPath: r.marker.path))
        // The shapes references use do run.
        for id in ["209", "ENG-42", "abc_1.2"] {
            #expect(await r.resolver().resolve([script.path, "{id}"], id: id, in: r.workspace) == id)
        }
    }

    // MARK: Built-in `#N` through `gh` (#612)

    /// A fake `gh` that prints its arguments and working directory as the issue's title, and a fixed body.
    private static let echoingGH = #"printf '{"title":"%s @ %s","body":"Rows get hover actions.\\nAnd a chip."}' "$*" "$(pwd)""#

    @Test func theIssueTitleAndBodyComeFromGhIssueViewInTheWorkspace() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.script(named: "gh", Self.echoingGH)
        let issue = try #require(await r.resolver().resolveIssue("596", in: r.workspace))
        #expect(issue.title == "issue view 596 --json title,body,labels,issueType @ \(r.workspace.path)")
        #expect(issue.body == "Rows get hover actions.\nAnd a chip.")
    }

    @Test func theKindComesFromTheTypeThenTheLabels() {
        typealias Kind = ResolvedIssue.Kind
        #expect(Kind(type: "Feature", labels: ["bug"]) == .feature)
        #expect(Kind(type: "Bug", labels: []) == .bug)
        #expect(Kind(type: "Task", labels: []) == .task)
        #expect(Kind(type: "Epic", labels: ["enhancement"]) == .feature)
        #expect(Kind(type: nil, labels: ["area:mac", "type: bug"]) == .bug)
        #expect(Kind(type: nil, labels: ["kind/feature"]) == .feature)
        // Where, not what; labels that disagree; nothing at all.
        #expect(Kind(type: nil, labels: ["area:docs"]) == nil)
        #expect(Kind(type: nil, labels: ["bug", "enhancement"]) == nil)
        #expect(Kind(type: nil, labels: []) == nil)
    }

    @Test func theKindIsReadFromTheSameAnswer() {
        let typed = ReferenceResolver.issue(fromJSON: #"{"title":"T","body":"","issueType":{"name":"Feature"},"labels":[]}"#)
        #expect(typed?.kind == .feature)
        let labelled = ReferenceResolver.issue(fromJSON: #"{"title":"T","body":"","issueType":null,"labels":[{"name":"bug"}]}"#)
        #expect(labelled?.kind == .bug)
    }

    /// An older `gh`, or a server without issue types, refuses the field: asked again without it. Any other failure isn't.
    @Test(arguments: [#"Unknown JSON field: "issueType""#, "GraphQL: Field issueType does not exist on type Issue"])
    func issueTypesUnknownToGhOrTheServerAreAskedAgainWithoutThem(refusal: String) async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.script(named: "gh", #"""
        case "$*" in *issueType*) echo '\#(refusal)' >&2; exit 1;; esac
        printf '{"title":"Queue rows","body":"","labels":[{"name":"enhancement"}]}'
        """#)
        #expect(await r.resolver().resolveIssue("596", in: r.workspace) == ResolvedIssue(title: "Queue rows", body: "", kind: .feature))

        try r.script(named: "gh", #"echo x >> "\#(r.marker.path)"; echo 'not logged in' >&2; exit 1"#)
        #expect(await r.resolver().resolveIssue("596", in: r.workspace) == nil)
        #expect(try String(contentsOf: r.marker, encoding: .utf8) == "x\n")
    }

    @Test func theBodyIsCappedAndControlCharactersDropped() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let long = String(repeating: "word ", count: 600)
        try r.script(named: "gh", #"printf '{"title":"Queue\\u001b[1m rows\\u0007","body":"a\\u0000b\\r\\n\#(long)"}'"#)
        let issue = try #require(await r.resolver().resolveIssue("596", in: r.workspace))
        #expect(issue.title == "Queue[1m rows")
        #expect(issue.body.hasPrefix("ab\nword word"))
        #expect(issue.body.count == ReferenceResolver.maxIssueBodyLength)
    }

    @Test func aFailingMissingOrOddGhIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        // No `gh` on the path at all.
        #expect(await r.resolver().resolveIssue("596", in: r.workspace) == nil)
        for body in [
            #"printf '{"title":"Fine","body":""}'; exit 1"#, // a non-GitHub remote, a missing issue, not logged in
            "echo not json",
            #"printf '{"title":"   ","body":"x"}'"#,
            #"printf '{"body":"x"}'"#,
        ] {
            try r.script(named: "gh", body)
            #expect(await r.resolver().resolveIssue("596", in: r.workspace) == nil, "\(body)")
        }
    }

    @Test func aMissingBodyIsEmpty() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.script(named: "gh", #"printf '{"title":"Queue rows","body":null}'"#)
        #expect(await r.resolver().resolveIssue("596", in: r.workspace) == ResolvedIssue(title: "Queue rows", body: ""))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowGhTimesOutToNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.script(named: "gh", "sleep 600")
        let clock = ManualClock()
        async let issue = r.resolver(timeout: .milliseconds(500), clock: clock).resolveIssue("596", in: r.workspace)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        #expect(await issue == nil)
    }

    @Test func onlyAnIssueNumberEverRuns() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.script(named: "gh", #"touch "\#(r.marker.path)"; printf '{"title":"x"}'"#)
        for number in ["-1", "ENG-42", "1 2", "", "0", "05", "--help", String(repeating: "9", count: 20)] {
            #expect(await r.resolver().resolveIssue(number, in: r.workspace) == nil, "\(number)")
        }
        #expect(!FileManager.default.fileExists(atPath: r.marker.path))
    }

    @Test func idCharsetIsLettersDigitsDotDashUnderscoreStartingWithALetterOrDigit() {
        #expect(ReferenceResolver.isSafeID("209"))
        #expect(ReferenceResolver.isSafeID("ENG-42"))
        #expect(!ReferenceResolver.isSafeID("-1"))
        #expect(!ReferenceResolver.isSafeID(".x"))
        #expect(!ReferenceResolver.isSafeID("é1"))
        #expect(!ReferenceResolver.isSafeID(String(repeating: "1", count: ReferenceMatcher.maxIDLength + 1)))
    }
}
