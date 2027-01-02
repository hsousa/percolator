import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// What the Overview says about a broken or out-of-date setup (#1731).
@Suite(.timeLimit(.minutes(1))) struct ProjectSetupNoticeWordsTests {
    private func outOfDate(_ files: [ProjectSetupFileChange]) -> ProjectSetupNoticeWords {
        ProjectSetupNoticeWords(.outOfDate(ProjectSetupChange(id: "c", files: files)))
    }

    @Test func aFailureNamesTheCommandAndTheSession() {
        let words = ProjectSetupNoticeWords(.broken(ProjectSetupFailure(command: "npm ci", session: "Fix Map Labels", exitCode: 1), missing: []))
        #expect(words.isBroken && words.title == "Worktree setup failed" && words.action == "Fix Setup…")
        #expect(words.detail == "“npm ci” ended with exit code 1 in “Fix Map Labels”. New worktrees may not work until this is fixed.")
    }

    @Test func missingFilesAreNamedUpToThree() {
        let one = ProjectSetupNoticeWords(.broken(nil, missing: [".env"]))
        #expect(one.title == "A file to copy is missing" && one.detail.hasPrefix("“.env” is no longer"))
        let five = ProjectSetupNoticeWords(.broken(nil, missing: ["a", "b", "c", "d", "e"]))
        #expect(five.title == "Files to copy are missing")
        #expect(five.detail.contains("“c”") && five.detail.contains("2 more") && !five.detail.contains("“d”"), "\(five.detail)")
        let both = ProjectSetupNoticeWords(.broken(ProjectSetupFailure(command: "make", session: "s", exitCode: 2), missing: [".env"]))
        #expect(both.title == "Worktree setup failed" && both.detail.contains("“.env”"))
    }

    @Test func aChangeNamesItsFiles() {
        let words = outOfDate([ProjectSetupFileChange(path: "package-lock.json", kind: .replaced, replacement: "pnpm-lock.yaml")])
        #expect(!words.isBroken && words.title == "Setup may be out of date" && words.action == "Review Setup…")
        #expect(words.detail == "“package-lock.json” was replaced by “pnpm-lock.yaml” since this project was set up.")
        let kinds = outOfDate([.init(path: "a", kind: .added), .init(path: "b", kind: .removed), .init(path: "c", kind: .changed), .init(path: "d", kind: .added)])
        #expect(kinds.detail.contains("“a” was added") && kinds.detail.contains("“b” was removed") && kinds.detail.contains("“c” changed"))
        #expect(kinds.detail.hasSuffix("1 more file changed."))
    }
}
