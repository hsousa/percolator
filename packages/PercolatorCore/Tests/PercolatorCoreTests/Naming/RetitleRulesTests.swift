import Foundation
import Testing
@testable import PercolatorCore

/// The pure rules #612 added: the branch-derived title, the re-title's prompt and the checks a re-title answer must pass.
@Suite(.timeLimit(.minutes(1))) struct RetitleRulesTests {
    // MARK: Branch titles

    @Test(arguments: [
        ("claude/596-queue-rows", "Queue Rows (#596)"),
        ("596-queue-rows", "Queue Rows (#596)"),
        ("hs/eng-89-fix-login-crash-now-please", "Fix Login Crash (ENG-89)"),
        ("ENG-89_fix_login", "Fix Login (ENG-89)"),
        ("feature/add-dark-mode", "Add Dark Mode"),
        ("fix_the.bug", "Fix The Bug"),
        ("612-issue", "Issue (#612)"),
        ("refactor", "Refactor"),
        ("fix-123-login", "Login (#123)"),
        ("issue-612-naming", "Naming (#612)"),
        ("feat/gh-42-dark-mode", "Dark Mode (#42)"),
        ("2026-11-14-release", "Release"),
    ])
    func aBranchNamesItsSession(branch: String, title: String) {
        #expect(NameNormalizer.branchTitle(branch) == title)
    }

    @Test(arguments: ["main", "master", "develop", "dev", "trunk", "Main", "origin/main", "596", "claude/", "", "---", "eng-89"])
    func aDefaultOrEmptyBranchNamesNothing(branch: String) {
        #expect(NameNormalizer.branchTitle(branch) == nil)
    }

    /// The branch the daemon made from the prompt only repeats the prompt: it names nothing.
    @Test func theDaemonsPlaceholderBranchIsRecognised() {
        let match = ReferenceMatcher.match("/ptr:issue 596", references: ResolvedAutoName.builtInReferences)
        let slug = NameNormalizer.placeholderBranchSlug(prompt: "/ptr:issue 596", match: match)
        #expect(slug == "596-issue")
        #expect(NameNormalizer.isPlaceholderBranch("596-issue", prompt: "/ptr:issue 596"))
        #expect(NameNormalizer.isPlaceholderBranch("hs/596-issue-2", prompt: "/ptr:issue 596", prefix: "hs/"))
        #expect(NameNormalizer.isPlaceholderBranch("hs-596-issue", prompt: "/ptr:issue 596", prefix: "hs-"))
        // A branch merely ending in the slug is somebody's own.
        #expect(!NameNormalizer.isPlaceholderBranch("hotfix-login", prompt: "fix login"))
        #expect(!NameNormalizer.isPlaceholderBranch("other/596-issue", prompt: "/ptr:issue 596"))
        #expect(!NameNormalizer.isPlaceholderBranch("claude/596-queue-rows", prompt: "/ptr:issue 596"))
        #expect(NameNormalizer.isPlaceholderBranch("fix-it", prompt: "fix it"))
        #expect(!NameNormalizer.isPlaceholderBranch("fix-it-later", prompt: "fix it"))
    }

    // MARK: The re-title's answer

    @Test func aWorkflowTitleIsRefusedUnlessThePersonAskedForIt() {
        #expect(!NameNormalizer.isAcceptableRetitle("Update Board Status", personMessages: ["/ptr:issue 596"]))
        #expect(!NameNormalizer.isAcceptableRetitle("Open Pull Request", personMessages: ["fix it"]))
        #expect(!NameNormalizer.isAcceptableRetitle("Monitor CI Run", personMessages: ["fix it"]))
        #expect(NameNormalizer.isAcceptableRetitle("Fix Flaky CI", personMessages: ["the CI is flaky, fix it"]))
        #expect(NameNormalizer.isAcceptableRetitle("Queue Row Hover Actions", personMessages: ["/ptr:issue 596"]))
    }

    @Test func anEchoedInstructionIsRefused() {
        #expect(!NameNormalizer.isAcceptableRetitle("Name Session After Work", personMessages: ["/ptr:issue 596"]))
        #expect(!NameNormalizer.isAcceptableRetitle("Keep Previous Title", personMessages: ["fix it"]))
        #expect(!NameNormalizer.isAcceptableRetitle("Work Complete", personMessages: ["fix it"]))
        // The person's own words are fair game.
        #expect(NameNormalizer.isAcceptableRetitle("Session Naming Fallbacks", personMessages: ["fix session naming fallbacks"]))
    }

    @Test func thePreviousTitleOrTheReferenceIsRefused() {
        #expect(!NameNormalizer.isAcceptableRetitle("Issue #217", personMessages: ["/ptr:issue 217"], previousTitle: "Issue #217", label: "#217"))
        #expect(!NameNormalizer.isAcceptableRetitle("issue #217", personMessages: [], previousTitle: "Issue #217", label: "#217"))
        #expect(!NameNormalizer.isAcceptableRetitle("Fix Issue 217", personMessages: [], previousTitle: "x", label: "#217"))
        #expect(!NameNormalizer.isAcceptableRetitle("Fix It", personMessages: [], previousTitle: "fix it (#7)", label: "#7"))
        #expect(NameNormalizer.isAcceptableRetitle("Sync Retry", personMessages: [], previousTitle: "Issue #217", label: "#217"))
    }

    @Test func aRetitleIsCappedAtFortyCharactersOnAWordBoundary() {
        let title = NameNormalizer.retitleTitle("Rework Session Naming From Referenced Issues And Branches")
        #expect(title == "Rework Session Naming From Referenced")
        #expect((title ?? "").count <= NameNormalizer.maxRetitleLength)
        #expect(NameNormalizer.retitleTitle("Fix Sync") == "Fix Sync")
    }

    // MARK: The re-title's prompt

    @Test func theRetitleTaskCarriesTheRulesThePreviousTitleAndTheFencedContext() throws {
        let context = RetitleContext.make(items: [RetitleContextTests.user("fix it"), RetitleContextTests.result("Updating the board.")], prompt: "fix it")
        let task = SessionNamer.retitleTask(previousTitle: "Fix It", context: context)
        #expect(task.contains("Previous title: Fix It"))
        #expect(task.contains("Read the person's messages first"))
        #expect(task.contains("Ignore workflow and operations"))
        #expect(task.contains("Leave out the person's instructions on how the agent should work"))
        #expect(task.contains("weak evidence"))
        #expect(task.contains("never a cosmetic paraphrase"))
        #expect(task.contains("Never repeat these instructions"))
        #expect(task.contains("at most 40 characters"))
        // The rules come before the data, and the old instruction line that was echoed back is gone.
        #expect(try #require(task.range(of: "Never repeat")).lowerBound < (try #require(task.range(of: "Updating the board."))).lowerBound)
        #expect(!task.contains("Name the session after what the work is about"))
    }
}
