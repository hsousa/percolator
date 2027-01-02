import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// What a clone says (#1726): its progress, the address field's hint, and each way it can fail.
@Suite(.timeLimit(.minutes(1))) struct CloneTextTests {
    private static let github = "https://github.com/acme/widgets"

    private func clone(
        _ phase: ProjectClone.Phase, url: String = github, percent: Int? = nil, failure: ProjectCloneFailure? = nil
    ) -> ProjectClone {
        ProjectClone(id: "1", url: url, path: "/h/Code/widgets", phase: phase, percent: percent, failure: failure)
    }

    private func failure(
        _ kind: ProjectCloneFailure.Kind, url: String = github, message: String? = nil, leftFiles: Bool? = nil, isLocal: Bool = true
    ) -> CloneText.Failure {
        CloneText.failure(
            clone(.failed, url: url, failure: ProjectCloneFailure(kind: kind, message: message, leftFiles: leftFiles)), hostName: "Studio", isLocal: isLocal)
    }

    @Test func aTitleIsTheShortNameOnGitHubAndTheAddressElsewhere() {
        #expect(CloneText.title(clone(.connecting)) == "acme/widgets")
        #expect(CloneText.title(clone(.connecting, url: "git@example.com:team/app.git")) == "git@example.com:team/app.git")
        #expect(CloneText.title(clone(.connecting, url: "nonsense")) == "nonsense")
    }

    @Test(arguments: [
        (ProjectClone.Phase.connecting, nil, "Connecting…", nil),
        (.unknown, nil, "Connecting…", nil),
        (.receiving, 50, "Receiving objects · 50%", 0.4),
        (.resolving, 50, "Resolving changes · 50%", 0.85),
        (.checkingOut, 100, "Checking out files · 100%", 1),
        (.adding, nil, "Adding the project…", 1),
    ] as [(ProjectClone.Phase, Int?, String, Double?)])
    func progressCountsTheWholeClone(phase: ProjectClone.Phase, percent: Int?, text: String, fraction: Double?) {
        let clone = clone(phase, percent: percent)
        #expect(CloneText.progress(clone) == text)
        #expect(CloneText.fraction(clone).map { ($0 * 1000).rounded() } == fraction.map { ($0 * 1000).rounded() })
    }

    @Test func theHintSaysWhatWillBeClonedOrWhatIsWrong() {
        func hint(_ address: String) -> (text: String, isProblem: Bool) {
            CloneText.hint(address: address, source: Result { () throws(CloneSource.Refusal) in try CloneSource(parsing: address) })
        }
        #expect(hint("  ") == ("For example acme/widgets or git@example.com:team/app.git", false))
        #expect(hint("acme") == ("Not a git URL or owner/repo yet", false), "someone still typing did nothing wrong")
        #expect(hint("acme/widgets") == (Self.github, false))
        #expect(hint("https://me:token@github.com/acme/widgets") == ("Percolator never takes a password. Remove it from the address.", true))
    }

    /// The person is told what to run, and where.
    @Test func aRefusedGitHubSignInSaysWhatToRun() {
        let here = failure(.signIn, message: "fatal: could not read Username")
        #expect(here.title == "Couldn’t clone acme/widgets")
        #expect(here.commands == ["gh auth login", "gh auth setup-git"])
        #expect(here.explanation.contains("on this Mac"))
        #expect(here.detail == nil, "git's words would only repeat it")
        #expect(here.leftover == "Nothing was left behind.")
        #expect(here.summary == "\(here.title). \(here.explanation)")
        #expect(failure(.signIn, isLocal: false).explanation.contains("on Studio"))
    }

    @Test func otherHostsAreToldAboutASSHKey() {
        let text = failure(.signIn, url: "https://example.com/team/app")
        #expect(text.commands.isEmpty)
        #expect(text.explanation.hasPrefix("example.com didn’t accept") && text.explanation.contains("SSH key"))
    }

    @Test(arguments: [
        ("git@example.com:team/app.git", "ssh -T git@example.com"),
        ("ssh://git@example.com:2222/team/app", "ssh -T -p 2222 git@example.com"),
        ("ssh://example.com/team/app", "ssh -T example.com"),
    ])
    func sshFailuresNameTheCommandThatChecksTheKey(url: String, command: String) {
        #expect(failure(.sshKey, url: url).commands == [command])
        #expect(failure(.hostKey, url: url).commands == [command])
    }

    /// The command is there to be pasted into a shell: an address that isn't one gives none.
    @Test(arguments: ["git@example.com;rm:x/y", "-oProxyCommand=x:a/b", "ext::sh -c x", Self.github])
    func noCommandIsMadeFromAnythingElse(url: String) {
        #expect(failure(.sshKey, url: url).commands.isEmpty)
    }

    @Test(arguments: [ProjectCloneFailure.Kind.notFound, .network, .stalled, .interrupted, .other])
    func theRestExplainsAndQuotesGitWhereItSaysMore(kind: ProjectCloneFailure.Kind) {
        let text = failure(kind, message: "fatal: x")
        #expect(text.commands.isEmpty && !text.explanation.isEmpty)
        #expect((text.detail == "fatal: x") == [.notFound, .network, .other].contains(kind))
    }

    @Test func aSentenceStartsWithTheHostsNameAsItIs() {
        #expect(failure(.network).explanation.hasPrefix("This Mac couldn’t reach GitHub"))
        #expect(failure(.hostKey, isLocal: false).explanation.hasPrefix("Studio doesn’t trust"))
    }

    @Test func whatCouldNotBeRemovedIsNamed() {
        #expect(failure(.other, leftFiles: true).leftover == "Some of its files may still be in /h/Code/widgets.")
        #expect(failure(.interrupted, leftFiles: true).summary.hasSuffix("/h/Code/widgets."), "the alert says so too")
    }

    @Test func itSaysWhereTheProjectTurnsUpAndWhoSignsIn() {
        #expect(CloneText.closing(space: "Work").contains("appears in Work"))
        #expect(CloneText.closing(space: nil).contains("in the sidebar"))
        #expect(CloneText.signInNote(hostName: "Studio", isLocal: true).contains("this Mac’s"))
        #expect(CloneText.signInNote(hostName: "Studio", isLocal: false).contains("Studio"))
    }
}
